# 好友出遊分帳 trip-split 部署步驟

已部署上線（2026-12-30）：https://tvgbw42rjk-coder.github.io/trip-split/ ，後端 setup.sql 已在既有 Supabase 專案執行，live API 測試全過、測試旅程已刪除。以下步驟為重建/維護參考。
**不要把 `ADMIN_LINK.txt` 上傳 GitHub 或傳給任何人**（已列入 `.gitignore`，上傳前再確認一次）。

## 架構

- 前端：`index.html` 單檔（手機優先、大字大按鈕、左上角版本徽章 `v1.45 · 2026-12-31`），放 GitHub Pages。
- 後端：既有 Supabase 專案新增 `trip_*` 資料表 + RPC（`setup.sql`），不動任何既有資料表。
  - 資料表 RLS 開啟、無 anon policy、無 table grant；只能透過 SECURITY DEFINER RPC 存取。
  - 身分：每人一條固定專屬連結；登入驗 SHA-256 雜湊，明碼另存 `token_plain` 供管理者點姓名複製同一條（只有管理者 RPC `trip_admin_get_member_link` 取得到，`trip_get_trip` 不回傳）。管理者 token 明碼不入庫。
  - 版面（v1.45）：總覽按鈕拿掉，只剩整寬橘色漸層「新增支出」；整頁淡綠漸層、支出卡片六色漸層加深＋同色邊框、誰墊付深色實心標籤、全程結算淡綠色塊＋轉帳白卡、成員管理白底框按鈕；總覽最下面一顆「成員管理」按鈕，點了跳窗（成員清單/加入成員/我的收款資訊）；改名稱與日期、鎖定、封存、刪除在旅程列表頁每趟「管理此旅程」裡，跟建立新旅程同一區，總覽不再出現管理整塊；日期旁顯示成員姓名（管理者點姓名複製連結）；明細跳窗每人應付藍色塊在收據照片最上面；墊付者/管理者可一次填每人金額（`trip_set_amounts`）；管理者可切換看成員介面（代入操作，紀錄標代填）。
  - 前端內的 Supabase publishable key 是公開金鑰，本身不能讀寫資料表。
- 收據照片：手機端壓縮（長邊 ≤1600px JPEG）後以 base64 存 `trip_receipts`，清單只回傳 metadata，點圖才取原圖。
- 同步：每 5 秒輪詢 + 回到前景時更新，右上角顯示同步時間；每人只能改自己的金額欄位，不會互相覆蓋。

## 部署步驟

### 1. Supabase 建表與 RPC

1. 開 Supabase Dashboard → 既有專案（與施工拍照同一個）→ SQL Editor → New query。
2. 貼上 `setup.sql` 全文，按 Run。腳本可重複執行（idempotent），只建立 `trip_*` 物件。
3. 驗證：Table Editor 出現 `trip_admin / trips / trip_members / trip_stops / trip_expenses / trip_participants / trip_receipts / trip_history` 共 8 張表；`trip_admin` 有 1 列（只有雜湊）。
4. 若 Run 出錯，截圖錯誤訊息回報，不要改既有資料表。

### 2. GitHub Pages

1. 新建 repo `trip-split`（帳號 `tvgbw42rjk-coder`）。
2. 上傳：`index.html`、`.gitignore`、`README-部署步驟.md`、`tests/`、`package.json`。
   `setup.sql` 只含管理者 token 雜湊，可上傳也可只留本機；`ADMIN_LINK.txt` 絕對不要上傳。
3. 上傳前 `git status` 確認清單裡沒有 `ADMIN_LINK.txt`。
4. repo Settings → Pages → Source 選 `main` 分支根目錄，儲存。
5. 等 Pages 建置完成，開 `https://tvgbw42rjk-coder.github.io/trip-split/`，
   應看到「需要專屬連結」畫面與版本徽章 `v1.45 · 2026-12-31`。

### 3. 管理者第一次使用

1. 開本機 `~/workspace/trip-split/ADMIN_LINK.txt` 裡的管理連結（只給 Max 本人）。
2. 建立旅程（名稱、日期）→ 點進旅程，按最下面「成員管理」加入好友。
3. 逐一加入好友名字，複製他的專屬連結傳給本人；連結固定同一條，之後點日期旁姓名或成員管理裡的複製按鈕就能再複製，不會換新（舊成員第一次點姓名會產生並固定，舊連結那一次失效）。
4. 建議先建一趟「測試」旅程，自己加兩個成員，用兩支手機（或無痕視窗）各開一條連結，
   同時填同一筆各自金額，確認同步、收據上傳、結算正確，再刪掉測試旅程。

### 4. 上線後驗證清單

- [ ] 管理連結能開、能建旅程/加成員；成員連結只能進自己的旅程。
- [ ] 成員連結在 LINE 內建瀏覽器點開正常，關掉重開仍記得身分（localStorage）。
- [ ] 三種模式各建一筆：平分（含餘數吸收者顯示）、各自負擔、混合。
- [ ] 金額對不上時顯示差額、未列入結算；管理者處理差額要填備註。
- [ ] 拍收據：辨識草稿出現（店名/日期/總金額）、可修正、照片存得進去、點圖放大。
- [ ] 無收據建立：沒寫備註會被擋；清單標示「未附收據」。
- [ ] 鎖定結算後成員不能再改；管理者回旅程列表「管理此旅程」解除。
- [ ] 複製結算明細貼到 LINE，內容沒有任何連結/token。

## 測試（本機）

```bash
cd ~/workspace/trip-split
node --test tests/unit.test.js   # 純邏輯 + OCR 解析 + SQL 靜態檢查
node --test tests/ui.test.js     # jsdom UI 流程（stub RPC）；需 jsdom（npm install 或 NODE_PATH）
```

## 注意事項

- 收據 OCR 用 Tesseract.js（CDN 釘版 5.1.0，chi_tra+eng），只在選照片時載入；
  辨識結果是草稿，一定要人工確認；CDN 被擋或辨識失敗不影響手動填寫與存照片。
- HEIC 照片若手機瀏覽器解不出來，會提示先截圖或轉 JPG。
- 沒網路時不能送出（會跳錯誤），等有網路再填，帳才不會亂。
- 要換管理者 token：產生新 token，更新 `trip_admin.token_hash` 為其 SHA-256，並更新
  `ADMIN_LINK.txt`；舊管理連結立刻失效。
- 完全移除（慎用，會刪掉所有分帳資料）：在 SQL Editor 依序 drop `trip_*` 函式與資料表，
  不要動其他專案的表。
