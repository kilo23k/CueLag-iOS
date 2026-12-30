# CueLag for iOS（純手機本機版 · Phase 1 YouTube Live）

把 **CueLag（延遲字幕）** 的核心概念完整移植到 iPhone 本機執行——免開電腦、免自架伺服器、零影片轉碼，支援原生全螢幕與 **iOS 子母畫面（PiP）同步字幕**。

## 核心原理

1. **內建 `WKWebView` 瀏覽器**：直接瀏覽或貼上 YouTube 直播網址（可登入帳號看會員直播），自動嗅探 iOS 原生 HLS 清單（`streamingData.hlsManifestUrl` / `.m3u8`）。
2. **雙軌時間平移（CueLag 靈魂）**：
   - **超前軌（`t = 0`）**：本機抽取最新切片音訊（同時支援 MPEG-TS 與 fMP4/CMAF），轉 16kHz PCM 透過 WebSocket 直連 Google **Gemini Live API**（預設 `gemini-4-live-translate`，支援自訂詞庫與 60 分鐘 `GoAway` 自動無縫重連）。
   - **延遲軌（`t - D` 秒）**：App 內透過 Apple `Network.framework`（`NWListener`）開啟只綁定 `127.0.0.1` 的本機 HLS 代理，將直播清單往回平移 5–25 秒，同時動態生成附帶精準 `X-TIMESTAMP-MAP=MPEGTS` 的 **Live WebVTT** 字幕軌。
3. **原生 `AVPlayerViewController` 播放**：影片零重編碼、原生支援子母畫面（PiP）與背景播放、App 內支援雙語字幕條、延遲滑桿微調、即時逐字稿與 `.txt` / `.srt` 匯出。

---

## 免 Mac 編譯與安裝步驟（搭配 `iloader`）

### 第一步：建立 GitHub 倉庫並上傳程式碼
1. 登入 [GitHub](https://github.com/new)，建立一個新倉庫（例如 `CueLag-iOS`，Public 或 Private 皆可）。
2. 在本機專案資料夾執行（把 `<你的帳號>` 換成你的 GitHub 帳號）：
   ```powershell
   cd C:\Users\denny\.gemini\antigravity\scratch\CueLag-iOS
   git init
   git branch -M main
   git add .
   git commit -m "Initial CueLag iOS Phase 1 (YouTube Live)"
   git remote add origin https://github.com/<你的帳號>/CueLag-iOS.git
   git push -u origin main
   ```

### 第二步：等待雲端免費 Mac 自動打包 `.ipa`
1. 打開你的 GitHub 倉庫頁 → 點上方 **`Actions`** 分頁。
2. 你會看到 **`Build CueLag iOS IPA`** 正在自動執行（約 3–5 分鐘）。
3. 變成綠色打勾 ✅ 後點進去，捲到最下方 **`Artifacts`** → 點擊 **`CueLag-iOS-unsigned`** 下載 zip 並解壓縮，裡面就是 `CueLag-iOS-unsigned.ipa`。

### 第三步：用 `iloader` 裝進 iPhone
1. 開啟 Windows 上的 **`iloader`**（或傳進手機的 **SideStore / LiveContainer**）。
2. 選擇 `CueLag-iOS-unsigned.ipa` 簽名安裝到 iPhone。
3. 第一次開啟若提示「未受信任的開發者」，到 iPhone **設定 → 一般 → VPN 與裝置管理** 信任你的 Apple ID 即可。

### 第四步：在 iPhone 上開始追直播
1. 打開 **CueLag** → 切到右下角 **「設定」** → 貼上你的 **Gemini API Key**（安全存在本機 Keychain）並設定自訂詞庫。
2. 切回 **「YouTube 直播」** 分頁，點進任何一場 YouTube 直播（或直接貼上直播連結）。
3. 底部彈出紅標 **`LIVE`** 卡片 → 點 **「開啟 CueLag 延遲字幕」**。
4. 等待約 10 秒緩衝（期間就能看到 Gemini 超前翻譯中），緩衝滿即自動同步開播！直接上滑回主畫面就會自動縮進帶同步中文字幕的 PiP 視窗。

---

## 實測回饋 / 除錯技巧
如果遇到特定 YouTube 直播沒抓到源、字幕偏移或連線中斷，請到 App 的 **「設定 → 診斷日誌 → 複製全部診斷日誌」** 貼給我，就能秒速定位並推送新版自動重編！
