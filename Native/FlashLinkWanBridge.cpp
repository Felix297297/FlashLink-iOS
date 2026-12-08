// SPDX-License-Identifier: GPL-3.0-only
#include "FlashLinkWanBridge.h"

#include <rtc/rtc.hpp>
#include <juice/juice.h>
#include <nlohmann/json.hpp>

#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <deque>
#include <filesystem>
#include <fstream>
#include <functional>
#include <future>
#include <list>
#include <memory>
#include <mutex>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
using Json = nlohmann::json;
using Channel = std::shared_ptr<rtc::DataChannel>;
namespace fs = std::filesystem;

namespace {

constexpr char prefix[] = "flashlink/stream/v1/";
struct Route { const char *name; int offset; };
constexpr std::array<Route, 3> tcp_routes{{{"session", -8}, {"https", -5}, {"rtsp", 21}}};
constexpr std::array<int, 3> udp_offsets{{9, 10, 11}};
constexpr size_t max_flows = 24;
constexpr size_t tcp_chunk = 8192;
constexpr size_t max_datagram = 16384;
constexpr size_t queue_limit = 256 * 1024;

std::mutex g_bridge_mutex;
std::thread g_bridge_thread;
std::atomic<bool> g_running{false};
std::atomic<bool> g_stop_requested{false};
fs::path g_signal_dir;
fl_wan_event_cb g_cb = nullptr;
void *g_cb_ctx = nullptr;
std::mutex g_cb_mutex;
std::string g_last_bridge_error;

void emit(const Json &event) {
    std::lock_guard<std::mutex> lock(g_cb_mutex);
    if (g_cb) {
        std::string line = event.dump();
        g_cb(line.c_str(), g_cb_ctx);
    }
}

void trace(const char *stage) {
    emit({{"event", "wan_trace"}, {"stage", stage}});
}

inline void check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

namespace net {
using Handle = int;
using Length = socklen_t;
constexpr auto invalid = -1;
inline int error() { return errno; }
inline bool pending(int code) { return code == EAGAIN || code == EWOULDBLOCK || code == EINPROGRESS || code == EINTR; }
inline void close_socket(Handle s) { ::close(s); }
constexpr int shut_write = SHUT_WR;

inline sockaddr_in loopback(int port) {
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(static_cast<unsigned short>(port));
    return addr;
}

class Socket {
    Handle handle = invalid;
public:
    explicit Socket(Handle value = invalid) : handle(value) {
        if (handle == invalid) return;
        int one = 1;
        setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        if (fcntl(handle, F_SETFL, O_NONBLOCK) == 0) return;
        close_socket(handle);
        throw std::runtime_error("could not configure nonblocking socket");
    }
    Socket(Socket &&other) noexcept : handle(std::exchange(other.handle, invalid)) {}
    Socket(const Socket &) = delete;
    ~Socket() { if (handle != invalid) close_socket(handle); }
    Handle get() const { return handle; }
};

inline Socket create(int type) {
    Socket s(::socket(AF_INET, type, 0));
    if (s.get() == invalid) throw std::runtime_error("could not create socket");
    return s;
}

inline void bind_local(const Socket &s, int port) {
    auto address = loopback(port);
    if (bind(s.get(), reinterpret_cast<sockaddr *>(&address), sizeof(address)) != 0)
        throw std::runtime_error("could not bind loopback port " + std::to_string(port));
}

inline void tcp_options(const Socket &s) {
    int one = 1;
    setsockopt(s.get(), IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
}

inline int send_stream(Handle s, const char *bytes, size_t count) {
    return static_cast<int>(::send(s, bytes, count, 0));
}
} // namespace net

enum class IceMode { Paired, RelayRequired };

struct Channels {
    Channel control, media;
    std::string route;
};

void observe_ice_checks(rtc::LogLevel level, const std::string &message) {
    if (level != rtc::LogLevel::Verbose || message.find(": juice: ") == std::string::npos) return;
    struct Event { std::string_view suffix; const char *stage; };
    static constexpr std::array<Event, 9> events{{
        {"Primary IPv4 mapping observed", "stun_primary_observed"},
        {"Alternate IPv4 mapping observed", "stun_alternate_observed"},
        {"IPv4 mappings match", "stun_mapping_same"},
        {"IPv4 mappings differ", "stun_mapping_changed"},
        {"IPv4 srflx peer check sent", "ice_peer_check_sent"},
        {"IPv4 srflx peer check send failed", "ice_peer_check_send_failed"},
        {"Received STUN Binding request", "ice_peer_request_received"},
        {"Candidate pair check succeeded", "ice_pair_response_received"},
        {"Candidate pair check failed", "ice_pair_check_failed"},
    }};
    static std::array<std::atomic<bool>, events.size()> reported{};
    for (size_t i = 0; i < events.size(); ++i) {
        const auto suffix = events[i].suffix;
        if (message.size() >= suffix.size() &&
            message.compare(message.size() - suffix.size(), suffix.size(), suffix) == 0 &&
            !reported[i].exchange(true)) {
            trace(events[i].stage);
        }
    }
}

void trace_candidates(const char *stage, const rtc::Description &description) {
    std::set<std::pair<rtc::Candidate::Type, rtc::Candidate::Family>> seen;
    for (auto candidate : description.candidates()) {
        candidate.resolve(rtc::Candidate::ResolveMode::Simple);
        if (!seen.emplace(candidate.type(), candidate.family()).second) continue;
        std::ostringstream type;
        type << candidate.type();
        auto family = candidate.family() == rtc::Candidate::Family::Ipv4 ? "ipv4" :
                      candidate.family() == rtc::Candidate::Family::Ipv6 ? "ipv6" : "unknown";
        emit({{"event", "wan_trace"}, {"stage", stage}, {"type", type.str()}, {"family", family}});
    }
}

void trace_ice(rtc::PeerConnection::IceState state) {
    using S = rtc::PeerConnection::IceState;
    switch (state) {
    case S::Checking: return trace("ice_checking");
    case S::Connected: return trace("ice_connected");
    case S::Completed: return trace("ice_completed");
    case S::Failed: return trace("ice_failed");
    case S::Disconnected: return trace("ice_disconnected");
    case S::Closed: return trace("ice_closed");
    default: return;
    }
}

void trace_peer(rtc::PeerConnection::State state) {
    using S = rtc::PeerConnection::State;
    switch (state) {
    case S::Connecting: return trace("peer_connecting");
    case S::Connected: return trace("peer_connected");
    case S::Failed: return trace("peer_failed");
    case S::Disconnected: return trace("peer_disconnected");
    case S::Closed: return trace("peer_closed");
    default: return;
    }
}

void validate_candidates(const rtc::Description &description) {
    const auto candidates = description.candidates();
    check(!candidates.empty(), "SDP has no candidates");
    for (const auto &c : candidates) {
        check(c.type() == rtc::Candidate::Type::Host ||
              c.type() == rtc::Candidate::Type::PeerReflexive ||
              c.type() == rtc::Candidate::Type::ServerReflexive ||
              c.type() == rtc::Candidate::Type::Relayed,
              "unexpected ICE candidate");
    }
}

bool reliable(const Channel &channel) {
    auto r = channel->reliability();
    return !r.unordered && !r.maxPacketLifeTime && !r.maxRetransmits;
}

void negotiate_client(rtc::PeerConnection &peer, const fs::path &directory, Channels &result, IceMode mode) {
    peer.onIceStateChange(trace_ice);
    peer.onStateChange(trace_peer);
    result.control = peer.createDataChannel(std::string(prefix) + "control");
    rtc::DataChannelInit init;
    init.reliability.unordered = true;
    init.reliability.maxRetransmits = 0;
    result.media = peer.createDataChannel(std::string(prefix) + "media", init);
    peer.setLocalDescription();

    auto deadline = Clock::now() + 120s;
    auto next_stop_check = Clock::now();
    bool received = false, published = false;
    auto remote = directory / "remote.sdp";
    while (Clock::now() < deadline) {
        if (g_stop_requested.load()) throw std::runtime_error("negotiation stopped");
        if (Clock::now() >= next_stop_check) {
            check(!fs::exists(directory / "stop"), "negotiation stopped");
            next_stop_check = Clock::now() + 100ms;
        }
        if (!received && fs::exists(remote)) {
            trace("remote_applying");
            try {
                check(fs::file_size(remote) <= 32768, "remote SDP too large");
                std::ifstream stream(remote, std::ios::binary);
                std::string sdp(std::istreambuf_iterator<char>{stream}, {});
                auto desc = rtc::Description(sdp, "answer");
                trace_candidates("remote_candidate", desc);
                validate_candidates(desc);
                peer.setRemoteDescription(desc);
            } catch (...) {
                trace("remote_rejected");
                throw;
            }
            trace("remote_applied");
            received = true;
            deadline = Clock::now() + 120s;
        }
        if (!published && peer.gatheringState() == rtc::PeerConnection::GatheringState::Complete) {
            auto desc = peer.localDescription().value();
            validate_candidates(desc);
            trace_candidates("local_candidate", desc);
            auto temp = directory / "local.sdp.tmp";
            std::ofstream stream(temp, std::ios::binary);
            stream << std::string(desc);
            stream.close();
            check(stream.good(), "could not write local SDP");
            fs::rename(temp, directory / "local.sdp");
            published = true;
            trace("local_published");
        }
        if (published && received && result.media && result.control &&
            result.media->isOpen() && result.control->isOpen()) {
            rtc::Candidate local, other;
            if (!peer.getSelectedCandidatePair(&local, &other)) {
                trace("selected_pair_missing");
                throw std::runtime_error("missing selected candidate pair");
            }
            const bool relayed = local.type() == rtc::Candidate::Type::Relayed ||
                                 other.type() == rtc::Candidate::Type::Relayed;
            if ((mode == IceMode::RelayRequired && !relayed) ||
                local.type() == rtc::Candidate::Type::Unknown ||
                other.type() == rtc::Candidate::Type::Unknown) {
                trace("direct_rejected");
                throw std::runtime_error("selected pair violates ICE policy");
            }
            trace("channels_open");
            result.route = relayed ? "relay" : "direct";
            if (!relayed && local.family() == other.family()) {
                if (local.family() == rtc::Candidate::Family::Ipv6) result.route = "ipv6";
                if (local.family() == rtc::Candidate::Family::Ipv4) result.route = "ipv4";
            }
            emit({{"event", "connected"}, {"route", result.route}});
            return;
        }
        check(peer.state() != rtc::PeerConnection::State::Failed &&
              peer.state() != rtc::PeerConnection::State::Closed,
              "direct connection failed");
        std::this_thread::sleep_for(10ms);
    }
    trace("negotiation_timeout");
    throw std::runtime_error("timed out waiting for direct connection");
}

IceMode configure_turn(const fs::path &dir, rtc::Configuration &config) {
    auto path = dir / "turn.json";
    if (!fs::exists(path)) return IceMode::Paired;
    check(fs::file_size(path) <= 8192, "invalid TURN configuration");
    std::ifstream file(path, std::ios::binary);
    auto item = Json::parse(file, nullptr, false);
    file.close();
    fs::remove(path);
    check(item.is_object() && item.contains("host") && item["host"].is_string() &&
          item.contains("port") && item["port"].is_number_unsigned() &&
          item.contains("username") && item["username"].is_string() &&
          item.contains("password") && item["password"].is_string() &&
          (!item.contains("relayOnly") || item["relayOnly"].is_boolean()),
          "invalid TURN configuration");
    auto host = item["host"].get<std::string>();
    auto port = item["port"].get<uint64_t>();
    auto user = item["username"].get<std::string>();
    auto password = item["password"].get<std::string>();
    config.iceServers.emplace_back(host, static_cast<uint16_t>(port), user, password);
    if (!item.value("relayOnly", false)) return IceMode::Paired;
    config.iceTransportPolicy = rtc::TransportPolicy::Relay;
    return IceMode::RelayRequired;
}

std::string resolve_observer_ipv4(const std::string &host) {
    in_addr numeric{};
    if (inet_pton(AF_INET, host.c_str(), &numeric) == 1) return host;
    std::packaged_task<std::string()> task([host] {
        addrinfo hints{}, *addresses = nullptr;
        hints.ai_family = AF_INET;
        hints.ai_socktype = SOCK_DGRAM;
        if (getaddrinfo(host.c_str(), nullptr, &hints, &addresses) != 0) return std::string{};
        char ip[INET_ADDRSTRLEN]{};
        if (addresses) {
            const auto *first = reinterpret_cast<const sockaddr_in *>(addresses->ai_addr);
            inet_ntop(AF_INET, &first->sin_addr, ip, sizeof(ip));
            freeaddrinfo(addresses);
        }
        return std::string(ip);
    });
    auto answer = task.get_future();
    std::thread(std::move(task)).detach();
    return answer.wait_for(600ms) == std::future_status::ready ? answer.get() : std::string{};
}

class TcpFlow {
    net::Socket socket;
    Channel channel;
    bool sent_fin = false, received_fin = false, acknowledged = false;
    rtc::binary pending;
    size_t offset = 0;
    enum : uint8_t { data, fin, ack };

    void send_flag(uint8_t flag) {
        std::byte byte{flag};
        channel->send(&byte, 1);
    }

    bool transmit() {
        if (sent_fin || channel->bufferedAmount() >= queue_limit) return false;
        std::array<std::byte, 1 + tcp_chunk> packet;
        packet[0] = std::byte{data};
        int n = static_cast<int>(recv(socket.get(), reinterpret_cast<char *>(packet.data() + 1), tcp_chunk, 0));
        if (n < 0) {
            check(net::pending(net::error()), "service read failed");
            return false;
        }
        if (n == 0) {
            sent_fin = true;
            send_flag(fin);
        } else {
            channel->send(packet.data(), static_cast<size_t>(n + 1));
        }
        return true;
    }

    bool deliver() {
        if (pending.empty()) {
            auto msg = channel->receive();
            if (!msg) return false;
            auto bytes = std::get_if<rtc::binary>(&*msg);
            check(bytes && !bytes->empty(), "invalid TCP message");
            auto kind = std::to_integer<uint8_t>(bytes->front());
            if (kind == fin && bytes->size() == 1 && !received_fin) {
                shutdown(socket.get(), net::shut_write);
                received_fin = true;
                send_flag(ack);
                return true;
            }
            if (kind == ack && bytes->size() == 1 && sent_fin && !acknowledged) {
                acknowledged = true;
                return true;
            }
            check(kind == data && !received_fin && bytes->size() > 1 && bytes->size() <= tcp_chunk + 1,
                  "invalid TCP data");
            pending = std::move(*bytes);
            offset = 1;
        }
        int n = net::send_stream(socket.get(), reinterpret_cast<char *>(pending.data() + offset), pending.size() - offset);
        if (n < 0 && net::pending(net::error())) return false;
        check(n > 0, "service write failed");
        offset += static_cast<size_t>(n);
        if (offset == pending.size()) pending.clear();
        return true;
    }

public:
    TcpFlow(net::Socket s, Channel ch) : socket(std::move(s)), channel(std::move(ch)) { net::tcp_options(socket); }
    ~TcpFlow() { try { channel->close(); } catch (...) {} }
    bool tick(bool &work) {
        if (channel->isClosed()) return false;
        if (!channel->isOpen()) return true;
        for (int i = 0; i < 8; ++i) {
            bool wrote = deliver(), read = transmit();
            if (!wrote && !read) break;
            work = true;
        }
        return !(sent_fin && received_fin && acknowledged && channel->bufferedAmount() == 0);
    }
};

class UdpRoute {
    net::Socket socket;
    sockaddr_in receiver{};
public:
    explicit UdpRoute(int port) : socket(net::create(SOCK_DGRAM)) {
        int bytes = 1024 * 1024;
        setsockopt(socket.get(), SOL_SOCKET, SO_RCVBUF, &bytes, sizeof(bytes));
        int reuse = 1;
        setsockopt(socket.get(), SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
#ifdef SO_REUSEPORT
        setsockopt(socket.get(), SOL_SOCKET, SO_REUSEPORT, &reuse, sizeof(reuse));
#endif
        net::bind_local(socket, port);
    }

    bool transmit(const Channel &channel, uint8_t route) {
        std::array<std::byte, max_datagram + 2> packet;
        packet[0] = std::byte{route};
        bool work = false;
        for (int i = 0; i < 128; ++i) {
            sockaddr_in origin{};
            net::Length len = sizeof(origin);
            int n = static_cast<int>(recvfrom(socket.get(), reinterpret_cast<char *>(packet.data() + 1), max_datagram + 1, 0,
                                              reinterpret_cast<sockaddr *>(&origin), &len));
            if (n < 0) break;
            work = true;
            if (n == 0 || n > static_cast<int>(max_datagram)) continue;
            if (origin.sin_addr.s_addr != htonl(INADDR_LOOPBACK)) continue;
            receiver = origin;
            if (channel->bufferedAmount() < queue_limit) channel->send(packet.data(), static_cast<size_t>(n + 1));
        }
        return work;
    }

    void deliver(const std::byte *bytes, size_t size) {
        if (receiver.sin_port != 0) {
            sendto(socket.get(), reinterpret_cast<const char *>(bytes), static_cast<int>(size), 0,
                   reinterpret_cast<sockaddr *>(&receiver), sizeof(receiver));
        }
    }
};

void run_bridge(fs::path dir, int base, std::string stun, std::string alternate_stun) {
    std::vector<net::Socket> listeners;
    for (auto &route : tcp_routes) {
        auto sock = net::create(SOCK_STREAM);
        int reuse = 1;
        setsockopt(sock.get(), SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
#ifdef SO_REUSEPORT
        setsockopt(sock.get(), SOL_SOCKET, SO_REUSEPORT, &reuse, sizeof(reuse));
#endif
        net::bind_local(sock, base + route.offset);
        check(listen(sock.get(), 8) == 0, "could not listen on client port");
        listeners.emplace_back(std::move(sock));
    }
    std::vector<UdpRoute> udp;
    for (int offset : udp_offsets) udp.emplace_back(base + offset);

    rtc::Configuration config;
    config.disableAutoNegotiation = true;
    config.mtu = 1200;
    config.maxMessageSize = max_datagram + 1;
    if (!stun.empty()) config.iceServers.emplace_back(stun);
    if (!alternate_stun.empty() && alternate_stun != stun) {
        const rtc::IceServer observer(alternate_stun);
        const auto ip = resolve_observer_ipv4(observer.hostname);
        if (!ip.empty()) config.iceServers.emplace_back(ip, observer.port);
    }
    auto mode = configure_turn(dir, config);
    rtc::InitLogger(rtc::LogLevel::Verbose, observe_ice_checks);
    rtc::PeerConnection peer(config);
    Channels channels;
    negotiate_client(peer, dir, channels, mode);
    juice_set_log_level(JUICE_LOG_LEVEL_WARN);
    rtc::InitLogger(rtc::LogLevel::Warning, observe_ice_checks);

    {
        auto route_tmp = dir / "route.tmp";
        std::ofstream route(route_tmp, std::ios::binary);
        route << channels.route;
        route.close();
        check(route.good(), "could not publish selected route");
        fs::rename(route_tmp, dir / "route");
    }
    {
        auto tmp = dir / "ready.tmp";
        std::ofstream marker(tmp, std::ios::binary);
        marker << "127.0.0.1:" << base;
        marker.close();
        check(marker.good(), "could not publish readiness");
        fs::rename(tmp, dir / "ready");
    }

    std::list<TcpFlow> flows;
    auto last_connected = Clock::now();
    auto next_stop_check = last_connected;
    while (!g_stop_requested.load() && !channels.control->isClosed() && !channels.media->isClosed()) {
        auto now = Clock::now();
        if (now >= next_stop_check) {
            if (fs::exists(dir / "stop")) break;
            next_stop_check = now + 100ms;
        }
        auto state = peer.state();
        if (state == rtc::PeerConnection::State::Failed || state == rtc::PeerConnection::State::Closed) break;
        if (state == rtc::PeerConnection::State::Connected) last_connected = now;
        if (now - last_connected > 15s) break;

        bool work = false;
        for (size_t i = 0; i < listeners.size(); ++i) {
            net::Socket socket(accept(listeners[i].get(), nullptr, nullptr));
            if (socket.get() == net::invalid || flows.size() >= max_flows) continue;
            auto channel = peer.createDataChannel(std::string(prefix) + tcp_routes[i].name);
            flows.emplace_back(std::move(socket), std::move(channel));
            work = true;
        }
        for (auto flow = flows.begin(); flow != flows.end();) {
            bool alive = false;
            try { alive = flow->tick(work); } catch (const std::exception &) {}
            if (alive) ++flow;
            else flow = flows.erase(flow);
        }
        for (size_t i = 0; i < udp.size(); ++i) {
            work |= udp[i].transmit(channels.media, static_cast<uint8_t>(i));
        }
        for (int i = 0; i < 384; ++i) {
            auto msg = channels.media->receive();
            if (!msg) break;
            work = true;
            auto bytes = std::get_if<rtc::binary>(&*msg);
            if (!bytes || bytes->size() < 2 || bytes->size() > max_datagram + 1) continue;
            auto r = std::to_integer<uint8_t>(bytes->front());
            if (r < udp.size()) udp[r].deliver(bytes->data() + 1, bytes->size() - 1);
        }
        if (!work) std::this_thread::sleep_for(1ms);
    }
    flows.clear();
    peer.close();
}

} // namespace

extern "C" {

int fl_wan_bridge_start(const char *signal_dir,
                        int base_port,
                        const char *stun,
                        const char *alternate_stun,
                        fl_wan_event_cb cb,
                        void *ctx) {
    if (!signal_dir || base_port < 1032 || base_port > 65514) return -1;
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    if (g_running.load()) return -1;
    if (g_bridge_thread.joinable()) g_bridge_thread.join();

    g_signal_dir = fs::path(signal_dir);
    if (!fs::is_directory(g_signal_dir)) return -1;
    g_stop_requested.store(false);
    g_running.store(true);
    {
        std::lock_guard<std::mutex> cblock(g_cb_mutex);
        g_cb = cb;
        g_cb_ctx = ctx;
        g_last_bridge_error.clear();
    }

    std::string stun_s = stun ? stun : "";
    std::string alt_s = alternate_stun ? alternate_stun : "";
    fs::path dir = g_signal_dir;

    g_bridge_thread = std::thread([dir, base_port, stun_s, alt_s]() {
        try {
            run_bridge(dir, base_port, stun_s, alt_s);
        } catch (const std::exception &e) {
            {
                std::lock_guard<std::mutex> cblock(g_cb_mutex);
                g_last_bridge_error = e.what();
            }
            emit({{"event", "error"}, {"message", e.what()}});
        }
        rtc::Cleanup().wait_for(1200ms);
        g_running.store(false);
        emit({{"event", "stopped"}});
    });
    return 0;
}

void fl_wan_bridge_stop(void) {
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    g_stop_requested.store(true);
    if (!g_signal_dir.empty() && fs::is_directory(g_signal_dir)) {
        std::ofstream(g_signal_dir / "stop").close();
    }
    if (g_bridge_thread.joinable()) {
        g_bridge_thread.join();
    }
    g_running.store(false);
}

int fl_wan_bridge_is_running(void) {
    return g_running.load() ? 1 : 0;
}

const char *fl_wan_bridge_last_error(void) {
    std::lock_guard<std::mutex> cblock(g_cb_mutex);
    return g_last_bridge_error.c_str();
}

} // extern "C"
