# CueLag for iOS

把 **CueLag（延遲同步即時翻譯）** 完整帶上 iPhone 本機執行——免開電腦、免自架伺服器、零影片轉碼，支援 **YouTube 直播**、**YouTube 一般影片** 與 **Weverse Live**，搭配原生全螢幕、**iOS 子母畫面（PiP）同步字幕**與 **iOS 26 Liquid Glass** 介面。

## 主要功能（v1.6.0）

- **雙模式時間平移翻譯與雙連線無縫交接**：
  - **HLS 直播（YouTube Live / Weverse Live）**：App 內透過 Apple `Network.framework`（`NWListener`）開啟本機 `127.0.0.1` HLS 時間平移代理（支援 AES-128 加密直播解密），讓畫面精準延遲 5–25 秒，同時超前抽取音訊直送 Google **Gemini Live API**（預設 `gemini-4-live-translate`）即時口譯，生成對準 `MPEGTS` 時間軸的 Live WebVTT 字幕。
  - **Make-Before-Break 雙連線無縫交接**：57 分鐘 `GoAway` 到期前或播放中切換詞庫／本場備註／語言／模型時，先預建備援連線並於 550ms 靜音停頓縫隙切換（逼近上限自動啟用 1.5 秒雙送＋重疊去重＋5 秒舊線排空），搭配 45 秒靜音心跳保活、時間軸嚴格排序防撞／晚到補位救場與診斷日誌 API Key 遮罩。
  - **原生 Weverse 3 直播與回放解析＋防卡片頭廣告**：內建 Weverse 3.20.5 簽章 API 解析器（自動沿用登入 Cookie 與 `wiw_account` SDK Token），並針對 Weverse 與 YouTube 實作已驗證正片權重保護與片頭廣告過濾，避免免費帳號被片頭廣告綁架鎖死。
  - **一般影片（YouTube VOD / Weverse 回放）**：透過靜音硬體解碼超前軌（`VODAudioTapScout`）超前拉音訊翻譯，支援手動拉進度條自動重建緩衝與飄移修正。
- **37 組豐富詞庫＋AI／Wikipedia 動態詞庫與 JSON 匯出入**：
  - 內建通用（67 條）＋ 19 組女團 ＋ 17 組男團詞庫，支援即時搜尋、已選膠囊列、分類折疊收合、Weverse／YouTube 自動偵測團體一鍵建議條，以及跨場次保留的單行「本場直播備註」。
  - 內建 **AI／Wikipedia 動態詞庫產生器**（支援團名、VTuber、遊戲、節目名、Wikipedia 網址或 Namuwiki 文字）與「我的詞庫」管理，支援 `.json` 檔案與剪貼簿匯出入，與 Chrome 版 **CueLagUI 1.6** 格式完全互通。
- **首頁、繼續觀看與自動檢查更新**：快速貼上網址直開（支援 `PasteButton` 與 `cuelag://open?url=` iOS 捷徑）、YouTube / Weverse 快速入口、自動記錄觀看進度，以及每 6 小時自動檢查 GitHub Releases 新版本（含一鍵下載最新 IPA）。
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
