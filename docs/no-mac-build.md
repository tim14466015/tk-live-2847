# 無 Mac 開發同測試方案

用戶冇 Mac，所以「天然直播」採用雲端 Mac 編譯。

## 推薦路線：Codemagic + TestFlight
1. 程式碼放上 GitHub 私人 repository。
2. Codemagic 連接 repository，用雲端 Mac 編譯 iOS App。
3. 用 App Store Connect API Key 做自動簽署。
4. 編譯完成自動上載 TestFlight。
5. 用戶用自己 iPhone 安裝 TestFlight 版本，真機測試螢幕廣播、聲音同鏡頭小畫面。

## 需要用戶親自處理
- Apple Developer Program 帳號（每年 US$99），用自己 Apple ID 登入同付款，唔好將密碼交畀其他人。
- GitHub 帳號同 Codemagic 帳號授權。
- 喺 App Store Connect 建立「天然直播」App 記錄同 API Key；API Key 只放入 Codemagic 安全設定，唔寫入程式碼。

## 免費原型方案
- 雲端 Mac 免費額度編譯未簽署 IPA，再用免費 Apple ID 經 AltStore／SideStore 簽署安裝到自己 iPhone。
- 免費簽署每 7 日到期，要重新簽署；每部裝置同時最多 3 個免費簽署 App。
- 免費方案唔可以用 TestFlight，唔可以上架 App Store，亦唔適合派畀其他用戶。
- Broadcast Extension 同 App Group 喺免費簽署下要真機驗證；部分簽署工具會改寫 App Group 識別碼，程式要支援讀取實際獲批嘅 App Group。
- 適合先驗證螢幕攝取、YouTube 推流、聲音同鏡頭小畫面；確認產品方向後，再買 Apple Developer Program 做 TestFlight 同正式上架。

## 注意
- Xcode Cloud 雖然包喺 Apple Developer Program 內，但首次設定 workflow 需要 Xcode，冇 Mac 時唔係最方便第一選擇。
- 雲端編譯解決「起 App」問題；螢幕廣播同鏡頭小畫面仍然要用真 iPhone 經 TestFlight 測試。
- Bundle ID 已定為 `com.tim14466015.tianranlive`，App Group 為 `group.com.tim14466015.tianranlive`。
