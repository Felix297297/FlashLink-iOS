# Cloudflare / WSS 公網隧道橋接器（Windows 輔助工具）

當身處極嚴格防火牆或對稱型 NAT，無法使用 FlashLink 原生 P2P 直連、亦未架設個人 TURN 伺服器或 Tailscale 時，可透過此零依賴 Python 腳本配合 Cloudflare Tunnel，將 FlashLink 的 TCP/UDP 串流封裝於 WebSocket (`wss://`) 傳送到 iPhone。

## 使用步驟（Windows）

1. 先啟動 `FlashLink-Windows-x64.exe`，確認顯示「已就绪」。
2. 啟動本橋接腳本（建議加上 `--token` 密碼）：
   ```powershell
   python tools\cf-tunnel-bridge\flashlink_ws_bridge.py --token mysecret123
   ```
3. 另開一個視窗啟動 Cloudflare Quick Tunnel（需先安裝 `cloudflared`）：
   ```powershell
   cloudflared tunnel --url http://127.0.0.1:47995
   ```
4. 複製終端機印出的 `https://xxxx.trycloudflare.com` 網址。
5. 在 iPhone 的 FlashLink App 中選擇「新增 → Cloudflare / WSS 公網隧道」，貼上該網址與相同 `--token` 即可連線！
