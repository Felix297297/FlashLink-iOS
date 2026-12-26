# FlashLink-iOS

> [!TIP]
> **📖 完整圖文安裝與使用教學（Notion）**：[點此查看 FlashLink-iOS 完整教學](https://feline-lillipilli-14f.notion.site/FlashLink-iOS-4301f38eb70f802bad39ec96405b9dd1?source=copy_link)

基於 [FlashLink](https://github.com/RicardoMin/FlashLink) 開發的獨立原生 **iOS** 遠端串流客戶端，完整相容原版 Windows 主機端（**v1.3.0** 及 v1.2.0）。

---

## ✨ 重點功能

- **原生 iOS 低延遲串流 & 背景保活**：VideoToolbox 硬體解碼（H.264 / HEVC）與 Opus 音訊，支援屋企 Wi-Fi 區網直連、外出 5G 經 **Tailscale** 遠端連線，滑出主畫面或切換 App 仍保持不斷線。
- **🎮 一鍵開 Game / Steam**：內建快速啟動器，支援一鍵打開 Steam 大螢幕、Steam 遊戲庫、指定 Steam AppID 遊戲或電腦本機 `.exe`。
- **📁 手機 ⇄ 電腦雙向傳檔案**：支援區網與 Tailscale 互傳任意檔案及原畫質相片／影片，免裝額外第三方套件，不開串流也能直接互傳。
- **🎛️ 懸浮控制中心（串流中即時調整）**：
  - 即時切換畫質碼率（10M / 20M / 40M / 自訂）、**自動調節碼率**（依網路延遲自動升降）、解析度與幀率
  - 聲音路由切換（僅手機播放並自動靜音電腦 / 雙端同時 / 僅電腦）
  - 隱私防窺黑屏（支援 v1.3.0 虛擬屏解析度自動匹配與 `FLASHLINK_STREAM/3` 狀態偵測）與多螢幕切換
- **⌨️ 完整操控體驗**：直接觸控／觸控板模式（長撳左鍵拖曳、雙指右鍵與流暢滾動）、75% 懸浮 PC 鍵盤（三指輕點呼出）、中文防錯位輸入、一鍵貼上手機剪貼簿、自訂螢幕快捷鍵，以及支援**自訂鍵位的 Xbox 虛擬手掣**（開啟手掣時自動鎖定觸控防誤觸）。

---

## 致謝與授權

- 原版 FlashLink 主機端與設計參考：[RicardoMin/FlashLink](https://github.com/RicardoMin/FlashLink)
- 串流核心協議：[moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c)
- 本專案採用 **GPL-3.0-only** 授權。
