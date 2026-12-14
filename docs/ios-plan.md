# iOS 版技術方案

## 目標
先做 iOS 版螢幕攝取直播 App：用戶授權後，將成部 iPhone 螢幕畫面直播出去，並可選擇加入咪高峰聲音。

## 建議架構
- 主 App：SwiftUI，負責直播設定、串流目的地、畫質選擇、開始／停止直播同狀態顯示。
- 螢幕攝取：ReplayKit Broadcast Upload Extension，負責接收系統全螢幕畫面、App 聲音同咪高峰聲音；切換去其他 App 時仍可繼續直播。
- 資料共享：App Group，令主 App 同 Broadcast Extension 共享直播設定同狀態。
- 編碼：H.264 影片 + AAC 聲音，優先使用硬件編碼。
- 推流：第一版先用 RTMP／RTMPS，方便接 YouTube、Twitch、Facebook 或自建伺服器；可評估 HaishinKit。
- 預設畫質：720p、30fps，兼顧清晰度、流量、耗電同 Extension 記憶體限制；之後再加 1080p 選項。

## 第一版功能（MVP）
1. 輸入 RTMP 伺服器地址同串流金鑰，金鑰安全儲存，唔寫入程式碼或普通文件。
2. 揀畫質同幀率。
3. 聲音模式自由選擇：只要 App 聲音／只要咪高峰／雙開同時收，預設雙開；兩路聲音可分別調校音量，直播期間可即時靜音其中一路。
4. 按開始直播後，彈出 iOS 系統廣播選擇器，由用戶親自授權。
5. 直播期間顯示狀態、時間、推流速度同錯誤提示。
6. 鏡頭小畫面：前置鏡頭以 Picture in Picture 浮窗疊喺螢幕一角，可開關、拖動同縮放；直播畫面會一齊攝入小畫面。
7. 停止直播、斷線重連同基本錯誤處理。

## 重要限制
- iOS 唔容許 App 靜靜雞攝取螢幕，開始廣播必須經系統授權介面。
- Broadcast Extension 資源有限，必須控制解像度、幀率同記憶體用量，唔好喺 Extension 入面做重型影像處理。
- 受 DRM 保護嘅影片內容有機會變黑畫面，屬系統限制。
- 鏡頭小畫面切換去其他 App 後要持續運作，需要 Picture in Picture 同 multitasking camera access；相關 entitlement 要向 Apple 申請，唔可以假設一定批。未批之前，鏡頭小畫面可能只喺 App 前台穩定運作，切換 App 後有機會暫停。貼圖、字幕等進階功能建議第二階段先加。
- 上架 App Store 需要 Apple Developer 帳號、隱私政策同清楚交代螢幕／咪高峰權限用途。

## 開發次序
1. 建立 Xcode 專案：主 App + Broadcast Upload Extension + App Group。
2. 做設定畫面同串流金鑰安全儲存。
3. 接通 ReplayKit，確認 Extension 收到畫面同聲音。
4. 接通 RTMP 推流，先去測試伺服器或私人直播驗證。
5. 加狀態監控、斷線重連同錯誤提示。
6. 真機測試：切換 App、鎖屏、來電、網絡切換、長時間直播同耗電。
7. TestFlight 測試後再準備 App Store 上架資料。

## 待用戶決定
- 直播去邊：YouTube／Twitch／Facebook／自建伺服器／其他 RTMP 目的地
- 是否需要鏡頭小畫面疊加
- 是否需要同時錄影保存到相簿
