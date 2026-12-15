# YouTube 直播設定

## 第一版做法：YouTube 登入為主
- 用戶㩒「登入 YouTube」，喺 Google 官方頁面登入同授權；App 唔會接觸用戶密碼。
- App 用 YouTube Data API v3 建立直播同串流，自動取得 RTMPS 地址同串流金鑰，唔使用戶手動複製。
- 用戶喺 App 設定直播標題同公開／不公開／私人，預設不公開，方便測試。
- OAuth token 同自動取得嘅串流金鑰只存喺共享 iOS Keychain，唔寫入程式碼、文件或截圖。
- 手動串流金鑰保留做進階後備，介面預設收起。
- 正式啟用登入前，要建立 Google Cloud 專案、啟用 YouTube Data API v3、建立 iOS OAuth Client ID；公開畀其他用戶使用前可能要完成 Google OAuth 驗證同 YouTube API 合規審核。

## 建議編碼設定
- 協定：RTMPS
- 影片：H.264，CBR
- 方向：直式同橫式都要，預設直式；開播前可切換，直播期間鎖定方向避免畫面比例突變
- 預設：720p／30fps；直式螢幕用 720×1280，橫式用 1280×720
- 影片碼率：預設 6 Mbps，可按網絡狀況調整；YouTube 720p30 H.264 建議範圍約 3–8 Mbps
- 關鍵幀：每 2 秒
- 聲音：AAC 立體聲，128 kbps，44.1 kHz
- 上傳網絡要預留約 20% 餘量，避免碼率貼近上傳上限造成窒格

## 用戶流程
1. 喺 App 登入 YouTube。
2. 設定直播標題、公開／不公開／私人。
3. 揀直式／橫式、畫質、咪高峰同 App 聲音。
4. 按開始直播，App 自動建立 YouTube 直播，再經 iOS 系統廣播選擇器授權。
5. App 確認 YouTube 收到畫面後正式開始直播。
6. 停止時 App 同時停推流同結束 YouTube 直播。

## 安全提醒
- 串流金鑰等同直播密碼，唔好傳畀其他人或貼喺公開地方。
- 如果金鑰外洩，立即喺 YouTube 重設。
- 測試時先用私人／不公開直播。

## 真正推流（2026-12-15，v0.2.0）

- 登入後㩒「準備直播」：App 用 YouTube Data API 自動建立 liveBroadcast（標題／公開程度、enableAutoStart + enableAutoStop、monitorStream 關閉（開住會停喺 testing 只有台主睇到））、liveStream（RTMP、720p、30fps）並 bind，攞 ingestion address + stream name，轉 RTMPS 推流。
- 一次性推流設定經 App Group UserDefaults 傳畀 Broadcast Extension（免費簽署下共享 Keychain access group 會被改寫，唔可靠），廣播結束即清除，唔長期保存金鑰。
- Extension 用 HaishinKit 2.3.3（RTMPHaishinKit + MediaMixer 多軌混音）：直式 720×1280／橫式 1280×720、H.264、碼率跟設定（預設 6Mbps）、keyframe 2 秒、AAC 128kbps 44.1kHz；音軌 0 咪高峰、音軌 1 App 聲音，按模式同音量混音。
- Extension 開始推流後，主 App 每約 6 秒 poll liveBroadcasts/liveStreams，stream active 且 broadcast 係 ready/testing 時主動 transition 去 live（冪等，失敗自動再試，唔中斷推流），狀態顯示「直播中（YouTube 已確認）」先代表觀眾睇到；切去其他 App 後返嚟會即刻補做。斷線自動重連最多 3 次；結束廣播後主 App 補 transition 去 complete（autoStop 多數已自動結束）。
- 手動串流金鑰後備：貼金鑰後㩒「準備直播」，直接推去 rtmps://a.rtmps.youtube.com/live2，唔經 API。
- 已知未驗證：真機推流、雙軌混音效果、App Group 共享喺 iLoader 免費簽署下行為、鏡頭小畫面未入直播畫面（之後階段）。
