# FlashLink-iOS

> [!TIP]
> **📖 完整圖文安裝與使用教學（Notion）**：[點此查看 FlashLink-iOS 完整教學](https://feline-lillipilli-14f.notion.site/FlashLink-iOS-4301f38eb70f802bad39ec96405b9dd1?source=copy_link)

基於 [FlashLink](https://github.com/RicardoMin/FlashLink) 開發的獨立原生 **iOS (iPhone / iPad)** 低延遲遠端串流客戶端，採用 SwiftUI + VideoToolbox 硬體解碼 + Opus 音訊 + `moonlight-common-c` + `libdatachannel`，完整相容原版 Windows 主機端（`FlashLink-Windows-x64.exe`）。

---

## ✨ 功能特色

- **區網 & 遠端跨網串流**：支援同一 Wi-Fi 自動探索直連，以及外出 5G 透過 **Tailscale**、FlashLink P2P/TURN 或 Cloudflare WSS 隧道遠端連線。
- **原畫低延遲解碼**：H.264 / HEVC 硬體解碼，支援串流中即時調整碼率（流暢 10M / 高清 20M / 超清 40M / 0.5–150 Mbps 自訂）、解析度（720p / 1080p / 1440p / 本機比例）與幀率（30 / 60 / 90 / 120 FPS）。
- **全桌面聲音路由**：即時切換「僅手機播放（自動靜音電腦）」、「雙端同時播放」、「僅電腦播放」。
- **隱私防窺黑屏 & 多螢幕切換**：串流時可一鍵熄滅電腦實體螢幕，並自由切換多台顯示器。
- **豐富觸控與輸入方式**：
  - 直接觸控 / 全螢幕觸控板（可調靈敏度、雙指滾輪、雙指縮放）
  - 內建 **75% 懸浮 PC 虛擬鍵盤**（三指輕點快速呼出）與中文輸入法傳送
  - **自訂螢幕快捷按鍵**與**半透明 Xbox 虛擬手掣**
  - 一鍵貼上 iPhone 剪貼簿文字到電腦
- **🎮 一鍵開 Game / Steam**：首頁及懸浮控制中心內建快速啟動器，支援一鍵打開 Steam 大螢幕、指定 Steam AppID 遊戲或本機 `.exe` 程式。
- **📁 手機 ⇄ 電腦雙向檔案傳輸**：支援區網與 Tailscale 互傳任意檔案與原畫質相片／影片，免裝額外第三方套件。

---

## 一、前期準備

1. **Windows 電腦端**：前往原作者頁面下載最新版 `FlashLink-Windows-x64.exe`：[FlashLink Releases](https://github.com/RicardoMin/FlashLink/releases/tag/v1.2.0)
2. **安裝 Sideloadly** 與 **官網版 iTunes**（請勿使用 Microsoft Store 版，供簽名安裝及 Wi-Fi 自動續簽使用）。
3. **遠端連線（選用但強烈推薦）**：電腦與 iPhone 各安裝免費的 **Tailscale** 並登入同一帳號。
4. **雙向傳檔案（選用）**：電腦安裝 **Python 3**（執行本倉庫內的 `file-transfer-host\啟動檔案傳輸服務.bat`）。

---

## 二、取得 `.ipa` 並安裝到 iPhone

### 取得 `.ipa`
- 前往本倉庫上方 **Actions → Build iOS IPA**，點進最新一次成功（綠色勾）的編譯紀錄，在最底下 **Artifacts** 下載 `flashlink-ios-arm64-unsigned.zip` 並解壓得到 `FlashLink-iOS-unsigned.ipa`。
- （或自行 Fork 本倉庫後推送即可透過 GitHub Actions 自動編譯。）

### 使用 Sideloadly 安裝
1. 用 USB 線連接 iPhone 與電腦，打開 **Sideloadly**。
2. 將 `FlashLink-iOS-unsigned.ipa` 拖進左側圖示區，輸入你的 Apple ID 後按 **Start**。
3. 首次打開 App 前：
   - 前往 iPhone「設定 → 一般 → VPN 與裝置管理」信任開發者憑證。
   - iOS 16 以上請確認「設定 → 隱私權與安全性 → **開發者模式**」已開啟。
4. **Wi-Fi 自動續簽（免每 7 天插線）**：
   - 在 iTunes 點選裝置摘要，勾選「透過 Wi-Fi 與此 iPhone 同步」並按完成。
   - 在 Sideloadly 左下角點亮自動續簽圖示。
   - 在 iPhone Wi-Fi 設定點選家裡 Wi-Fi 右側的 `i`，關閉「私人 Wi-Fi 位址」。

---

## 三、連接設備

### 1. 區域網路（Wi-Fi）首次配對
1. 在電腦啟動 `FlashLink-Windows-x64.exe`。
2. 確保 iPhone 與電腦連上同一個 Wi-Fi（建議 5GHz），首次開啟 FlashLink App 時請**允許「區域網路」權限**。
3. App 會自動探索到你的電腦，點擊電腦卡片並核對雙邊 4 位數確認碼即可完成配對。

### 2. 遠端連接（5G / 外出 Wi-Fi）
推薦使用 **Tailscale**（最穩定，突破電訊商 5G 對稱型 NAT）：
1. 電腦與 iPhone 皆開啟 **Tailscale** 並登入同一個帳號。
2. 在 Tailscale 查看電腦的 `100.x.y.z` IPv4 位址。
3. 打開 iPhone FlashLink，點電腦卡片右上角的 **設定圖示（🎚）**：
   - 連線模式選擇 **「指定 IP / Tailscale / DDNS 直連」**
   - 在「直連位址」填入電腦的 Tailscale IP（例如 `100.73.77.58`）並按儲存。
4. 之後在外面用 5G 直接點電腦卡片即可遠端連線。

> 💡 **降低 5G 延遲小技巧**：如果 Tailscale 顯示 `DERP-relayed`（中轉），可在家中路由器開啟 **UPnP**（或將 `UDP 41641` 轉發至電腦），或開啟路由器 **IPv6**，即可切換為 Direct 直連（延遲可降至 ~20–35ms）。外出建議在懸浮控制中心將碼率設為 **6–10 Mbps + HEVC**，畫質清晰又省流量（約 2.5–4.5 GB/小時）。

*(進階用戶亦可使用本倉庫內建的 `cf-tunnel-bridge/` 搭配 Cloudflare WSS 隧道，或設定個人 TURN 中繼。)*

---

## 四、額外功能

### 1. 一鍵開 Game / Steam
- 在首頁「**一鍵開 Game**」區塊，或串流中的「**懸浮控制中心 → 開 Game**」分頁，點擊右上角 **「新增」** 即可建立捷徑：
  - **Steam 遊戲（AppID）**：輸入遊戲的 Steam AppID（例如 Steam 商店網址 `store.steampowered.com/app/1245620/` 中的 `1245620`），點擊後自動連線並啟動該遊戲。
  - **指定 `.exe` 程式**：輸入電腦上程式的完整路徑（例如 `D:\Games\MyGame\game.exe`），即可一鍵啟動。
- 內建「Steam 大螢幕」與「Steam 遊戲庫」預設捷徑，點一下即開。

### 2. 手機 ⇄ 電腦雙向傳檔案
1. **電腦端**：打開本倉庫 `file-transfer-host\` 資料夾，雙擊 **`啟動檔案傳輸服務.bat`**（首次執行若 Windows 防火牆彈出提示，請勾選「私人網路」並允許存取）。
2. 記下黑色視窗顯示的 **6 位數安全碼（Token）**（只會產生一次並自動保存）。
3. **手機端**：點擊首頁電腦卡片右下角的 **「傳檔案」**（無需進入桌面串流），或串流中點 **懸浮控制中心 →「檔案傳輸」**。
4. 確認電腦 IP（支援區網 IP 與 Tailscale IP 一鍵切換），輸入 6 位數安全碼按 **「連線」**（之後會自動記住）：
   - **手機 → 電腦**：點「傳送檔案到電腦」或「傳送相片／影片」，檔案預設儲存在電腦 `桌面\FlashLink接收\`（亦可先切換至任意資料夾再上傳）。
   - **電腦 → 手機**：直接瀏覽電腦的桌面、下載、C:/D: 磁碟，點選任何檔案即可下載並存到 iPhone「檔案」或「相簿」。

---

## 致謝與授權

- 原版 FlashLink 主機端與設計參考：[RicardoMin/FlashLink](https://github.com/RicardoMin/FlashLink)
- 串流核心協議：[moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c)
- 本專案採用 **GPL-3.0-only** 授權。
