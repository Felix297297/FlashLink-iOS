# FlashLink-iOS（獨立原生 iOS 客戶端）

全新獨立的原生 iOS (Swift + VideoToolbox + Opus + `moonlight-common-c` + `libdatachannel`) 串流客戶端，直接相容 `FlashLink-Windows-x64.exe`。

## 一、部署上 GitHub 自動編譯 `.ipa`

1. 在 GitHub 建立一個新倉庫（建議選 **Private** 私人倉庫，名稱例如 `FlashLink-iOS`）。
2. 在本資料夾打開 PowerShell 並推送上去：
   ```powershell
   git init
   git branch -M main
   git add .
   git commit -m "Initial FlashLink iOS"
   git remote add origin https://github.com/你的帳號/FlashLink-iOS.git
   git push -u origin main
   ```
3. 推送後會自動觸發 **GitHub Actions → Build iOS IPA**（也可手動按 **Run workflow**），等待約 5–10 分鐘。
4. 編譯成功後，在該次執行頁面最底下的 **Artifacts** 下載 `flashlink-ios-arm64-unsigned.zip`，解壓得到 `FlashLink-iOS-unsigned.ipa`。

## 二、安裝到 iPhone

1. 在 Windows 下載免費的 **Sideloadly**（或 **AltStore / SideStore**）。
2. 用 USB 線接上 iPhone，把 `FlashLink-iOS-unsigned.ipa` 拖進 Sideloadly，輸入你的 Apple ID 簽名安裝。
3. 首次打開 App 前，在 iPhone「設定 → 一般 → VPN 與裝置管理」信任你的開發者憑證即可（免費 Apple ID 每 7 天需續簽一次）。

## 三、連線方式（區網 & 遠端）

電腦端執行 `FlashLink-1.2.0\FlashLink-1.2.0\install\FlashLink-Windows-x64.exe`：
* **屋企區網首次配對**：同一 Wi-Fi 開 iPhone App 點電腦核對確認碼。
* **出街遠端玩（3 種方式任選）**：
  1. **FlashLink 原生跨網 P2P / 個人 TURN**：配對過一次後直接點擊電腦卡片連線。
  2. **Tailscale 直連**：電腦與 iPhone 各裝 Tailscale，在 App 填入電腦的 `100.x.y.z` 位址。
  3. **Cloudflare WSS 公網隧道**：參考 `cf-tunnel-bridge/README.md` 執行 `python cf-tunnel-bridge\flashlink_ws_bridge.py` + `cloudflared`。
