# CueLag for iOS

把 **CueLag（延遲同步即時翻譯）** 完整帶上 iPhone 本機執行——免開電腦、免自架伺服器、零影片轉碼，支援 **YouTube 直播**、**YouTube 一般影片** 與 **Weverse Live**，搭配原生全螢幕、**iOS 子母畫面（PiP）同步字幕**與 **iOS 26 Liquid Glass** 介面。

## 主要功能（v1.5.5）

- **雙模式時間平移翻譯**：
  - **HLS 直播（YouTube Live / Weverse Live）**：App 內透過 Apple `Network.framework`（`NWListener`）開啟本機 `127.0.0.1` HLS 時間平移代理，讓畫面精準延遲 5–25 秒，同時超前抽取音訊直送 Google **Gemini Live API**（預設 `gemini-4-live-translate`）即時口譯，生成對準 `MPEGTS` 時間軸的 Live WebVTT 字幕。
  - **原生 Weverse 3 直播與回放解析**：內建 Weverse 3.20.5 簽章 API 解析器（自動沿用內建瀏覽器登入 Cookie 與 `wiw_account` SDK Token），即時直播（`ONAIR` HLS）與直播回放（1080p MP4／Akamai 簽章 HLS）皆可直接偵測播放，也支援從首頁直接貼網址或「繼續觀看」一鍵直開。
  - **一般影片（YouTube VOD / Weverse 回放）**：透過靜音硬體解碼超前軌（`VODAudioTapScout`）超前拉音訊翻譯，支援手動拉進度條自動重建緩衝與飄移修正。
- **首頁與繼續觀看**：快速貼上網址直開（支援 `PasteButton` 與 `cuelag://open?url=` iOS 捷徑）、YouTube / Weverse 快速入口、自動記錄觀看進度（6 小時內有效簽章串流秒開續播，過期自動走內建瀏覽器無縫重取）。
- **21 組 K-pop 專屬詞庫包**：內建通用 + 13 組女團 + 7 組男團詞庫（支援播放器內即時熱切換，不需中斷直播）與自訂詞庫。
- **直播畫質鎖定與微調**：支援 4 段直播畫質鎖定（最高 / 720p / 480p / 自動，即時切換不斷線）、直播與影片獨立延遲秒數、0.2 秒字幕偏移微調、雙語顯示與 `.txt` / `.srt` 逐字稿匯出。
- **原生 iOS 26 Liquid Glass**：Xcode 26 SDK 編譯，支援懸浮毛玻璃分頁列、Apple Music 風格迷你播放器與內建瀏覽器下滑自動收起底部導覽列。

---

## 直接下載安裝（免編譯）

1. 前往本倉庫右側的 [**Releases**](https://github.com/kilo23k/CueLag-iOS/releases/latest) 下載最新的 `CueLag-iOS-v*.ipa`。
2. 使用 Windows **`iloader`**（或 **SideStore / AltStore / LiveContainer**）簽名安裝至 iPhone。
3. 首次安裝若提示「未受信任的開發者」，到 iPhone **設定 → 一般 → VPN 與裝置管理** 信任你的 Apple ID。
4. 開啟 **CueLag** → 前往 **「設定」** 貼上你的 **Gemini API Key**（加密存於本機 Keychain）即可開始使用。

---

## 自行編譯（GitHub Actions 免 Mac）

- 推送到 `main` 分支會自動透過 `macos-15-intel` + Xcode 26 打包未簽名 IPA，並在 **Actions → Artifacts** 提供下載。
- 推送 `v*` 標籤（例如 `git tag -a v1.5.3 -m "..." && git push origin v1.5.3`）會自動建立正式 **GitHub Release** 並附上 `CueLag-iOS-v1.5.3.ipa`。

---

## 疑難排解

若遇到特定直播無法偵測串流、字幕偏移或連線中斷，可至 App **「設定 → 診斷日誌 → 複製全部診斷日誌」** 查看詳細事件。
