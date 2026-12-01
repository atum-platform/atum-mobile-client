# App Store 1.0 listing copy

This is the paste-ready copy for each App Store Connect (ASC) localization, for version 1.0. It goes with [app-store-1.0.md](app-store-1.0.md).

The app ships five languages: `vi` (development language), `en`, `ja`, `zh` and `zh-Hant` (`ios/project.yml` `developmentLanguage: vi`; every key in `ios/Vendor/AtumDesign/Localizable.xcstrings` has those five). The matching ASC locales are `vi` (primary), `en-US`, `ja`, `zh-Hans` and `zh-Hant`. All five already exist in ASC.

## What changed from the copy already in ASC, and why

ASC already holds a name, subtitle, description, keywords and promotional text for every locale. That copy was written for accounts with beta features. Version 1.0 ships to accounts **without** them, and for those accounts:

| Claim in the current ASC copy | What a public account sees | Change |
| --- | --- | --- |
| "Team Space brings people and assistants together in channels and threads" | The Team space tab is drawn subdued, labelled "Team space · Coming soon", and opens "Coming soon / This place is not ready yet." (`ios/Sources/AtumChat/TeamSpaceBetaGate.swift`, `ios/App/Shell/RootTabs.swift:117-142`, `:243-261`) | Removed |
| "Invite teammates with a link" | Invite links redeem into Team Space companies (`ios/App/Company/CompanyInviteModel.swift`), which are gated | Removed |
| "Mentions and replies land in one Activity view" | The Activity/Mentions list is part of Team Space (`ios/App/Company/CompanySpaceViews.swift:280-353`) | Removed |
| "Find skills, assistants and pets … in the Store" | The tab is called **Discover**. Skills and hired assistants show "Coming soon" (`StoreBetaGate.requiresBeta`, `ios/App/Store/StoreCommercePresentation.swift:150-158`). Pets can be bought | Pets in Discover only |
| "For your life, your work and your whole company" | "Whole company" means Team Space | Now "your life and your work" |
| `vi` subtitle "Đội ngũ AI cho bạn và công ty" | Same "company" claim | Now "Bạn nói. Atum làm.", the `en` subtitle's equivalent |
| Keywords "workspace", "lịch,nhắc việc" (calendar, reminders), "工作空间" | Workspace means Team Space. Calendar works only through a Google connection made on the Mac (`connections.sheet.needsMac`) | Replaced with words for features that ship |

**Added** (each ships to every account):

- Dictation: `NSMicrophoneUsageDescription`, `dictationStart`.
- Group chats with assistants: `group-picker-copy … filter.assistant`.
- Drive viewing and sharing: `docs/ports/drive-revamp.md`; Drive is always available, `ios/App/AppRoot.swift:440-442`.
- Report and Block: `docs/ports/report-block.md`, `docs/ports/report-bot-messages.md`.
- The 18+ statement: sign-in legal line `src.matrix.sign-in-copy.copies.legal`, privacy policy §10.
- A Terms link.

Product nouns follow the exported app copy: Routines (`Việc định kỳ`, `定期タスク`, `例行任务`, `例行任務`), Discover (`Khám phá`, `見つける`, `发现`, `探索`), Drive, Pets, Report and Block.

**Not mentioned anywhere:**

- No paid/bonus split, exchange rate or currency conversion.
- No price. Prices appear only as App Store prices on the product page.
- No end-to-end encryption claim. Most rooms are not end-to-end encrypted by default (privacy policy summary; `docs/ports/release-blockers.md` E2EE qualification).

**Leave the What's New field empty.** ASC does not offer it for an app's first version.

**If the beta gates are removed before submission** (see blocker B1 in [app-store-1.0.md](app-store-1.0.md)), the Team Space lines may go back in, but only for what a reviewer's account can open.

Length limits:

| Field | Limit |
| --- | --- |
| Name | 30 |
| Subtitle | 30 |
| Promotional text | 170 |
| Description | 4,000 |
| Keywords | 100 |

All values below were measured in characters (Python `len`). ASC counts characters, not bytes: the keyword values already live in `vi` and `ja` are over 100 UTF-8 bytes and were accepted.

URL fields (same in every locale):

| Field | Value |
| --- | --- |
| Marketing URL | `https://atumplatform.com` (already set) |
| Support URL | `https://atumplatform.com` (already set; the page has a `mailto:support@…` link). **Owner:** a dedicated support page is better. `https://atumplatform.com/support` currently returns the home page, because the site serves every unknown path as the home page with status 200. |
| Privacy Policy URL | `https://atumplatform.com/privacy` (already set; app-information level) |

---

## vi (primary)

**Name** (4): keep `Atum`

**Subtitle** (18):

```
Bạn nói. Atum làm.
```

**Promotional text** (120):

```
Đội ngũ AI của bạn, giờ có trên iPhone. Trò chuyện với trợ lý, chạy việc định kỳ và nhắn tin với mọi người ở bất cứ đâu.
```

**Keywords** (100):

```
trợ lý AI,đội ngũ AI,trò chuyện,nhóm,công việc,năng suất,AI Việt Nam,chatbot,việc định kỳ,chiêm tinh
```

**Description:**

```
Bạn nói. Atum làm.

Atum là một đội ngũ AI hiểu bạn, dùng công cụ của bạn và làm đến khi xong việc. Cho cuộc sống và công việc của bạn.

TRỢ LÝ CỦA BẠN, NGAY TRONG TÚI
• Trò chuyện với trợ lý của riêng bạn: hỏi, giao việc, theo dõi tiến độ.
• Đặt việc định kỳ chạy theo lịch, tạm dừng chỉ bằng một lần vuốt.
• Chọn mô hình AI mà trợ lý dùng để trả lời.
• Nói thay vì gõ: bấm nút micrô để nhập bằng giọng nói.

NGƯỜI VÀ TRỢ LÝ Ở CÙNG MỘT NƠI
• Nhắn tin với mọi người và thêm trợ lý vào nhóm trò chuyện.
• Xem và chia sẻ tệp trong Drive.

ỨNG DỤNG VÀ KHÁM PHÁ
• Trò chuyện với các ứng dụng như Moon (chiêm tinh) và Andy (người bạn lắng nghe) ngay trong Atum.
• Tìm thú cưng cho trợ lý của bạn trong Khám phá.

LIỀN MẠCH VỚI ATUM CHO MAC
• Tiếp tục mọi cuộc trò chuyện từ chỗ bạn dừng trên máy Mac.
• Thông báo cho biết ai nhắn và nhắn ở đâu.

AN TOÀN VÀ QUYỀN RIÊNG TƯ
• Báo cáo tin nhắn hoặc người dùng, và chặn bất kỳ ai, ngay trong cuộc trò chuyện.
• Thông báo đẩy không mang nội dung tin nhắn; iPhone tự tải nội dung từ máy chủ của Atum.
• Atum dành cho người từ 18 tuổi trở lên.

Chính sách quyền riêng tư: https://atumplatform.com/privacy
Điều khoản sử dụng: https://atumplatform.com/terms
Hỗ trợ: support@atumplatform.com
```

---

## en-US

**Name** (13): keep `Atum: AI Team`

**Subtitle** (25): keep

```
You say it. Atum does it.
```

**Promotional text** (120):

```
Your AI team, now on iPhone. Chat with your assistant, run routines and message the people you work with, from anywhere.
```

**Keywords** (100). This avoids repeating "Atum", "AI" and "Team", which the name already indexes:

```
assistant,agent,chatbot,routines,productivity,group chat,messaging,dictation,astrology,Vietnam,tasks
```

**Description:**

```
You say it. Atum does it.

Atum is an AI team that knows you, works in your tools and sees every task through. For your life and your work.

YOUR ASSISTANT, IN YOUR POCKET
• Chat with your own assistant: ask, hand off work, follow up.
• Set up routines that run on a schedule, and pause one with a swipe.
• Choose the AI model your assistant answers with.
• Speak instead of typing: tap the mic to dictate.

PEOPLE AND ASSISTANTS, TOGETHER
• Message people and add your assistants to group chats.
• View and share files in Drive.

APPS AND DISCOVER
• Chat with apps like Moon (astrology) and Andy (a companion who listens) right inside Atum.
• Find pets for your assistants in Discover.

IN STEP WITH ATUM FOR MAC
• Pick up any conversation where you left off on your Mac.
• Notifications show who wrote and where.

SAFETY AND PRIVACY
• Report messages or people, and block anyone, right from the chat.
• Push notifications never carry message content; your iPhone fetches it from Atum's servers itself.
• Atum is for people aged 18 and over.

Privacy policy: https://atumplatform.com/privacy
Terms of use: https://atumplatform.com/terms
Support: support@atumplatform.com
```

---

## ja

**Name** (4): keep `Atum`

**Subtitle** (15): keep

```
暮らしと仕事のためのAIチーム
```

**Promotional text** (64):

```
あなたのAIチームがiPhoneに。アシスタントとチャットし、定期タスクを動かし、どこからでも人とメッセージをやり取りできます。
```

**Keywords** (58):

```
AIアシスタント,AIチーム,チャット,グループ,生産性,エージェント,定期タスク,チャットボット,音声入力,占星術
```

**Description:**

```
あなたが話せば、Atumが動きます。

Atumは、あなたを理解し、あなたのツールを使い、最後までやり遂げるAIチームです。暮らしにも、仕事にも。

ポケットの中のアシスタント
• 自分専用のアシスタントとチャット:質問、仕事の依頼、進み具合の確認。
• スケジュールで動く定期タスクを設定し、スワイプひとつで一時停止。
• アシスタントが回答に使うAIモデルを選べます。
• 入力の代わりに話すだけ:マイクボタンをタップして音声入力。

人とアシスタントが一緒に
• 人とメッセージをやり取りし、グループチャットにアシスタントを追加できます。
• Driveのファイルを表示・共有できます。

アプリと「見つける」
• Moon(占星術)やAndy(話を聞いてくれる相棒)などのアプリと、Atumの中で直接チャット。
• 「見つける」で、アシスタントのペットを見つけられます。

Mac版Atumとつながる
• Macで中断した会話の続きから再開できます。
• 通知には、誰がどこで送ったかが表示されます。

安全とプライバシー
• チャットから、メッセージや人を報告したり、相手をブロックしたりできます。
• プッシュ通知にメッセージの内容は含まれません。内容はiPhoneがAtumのサーバーから直接取得します。
• Atumは18歳以上の方を対象としています。

プライバシーポリシー:https://atumplatform.com/privacy
利用規約:https://atumplatform.com/terms
サポート:support@atumplatform.com
```

---

## zh-Hans (app locale `zh`)

**Name** (4): keep `Atum`

**Subtitle** (15): keep

```
为生活和工作打造的 AI 团队
```

**Promotional text** (46):

```
你的 AI 团队,现已登陆 iPhone。随时随地与助手聊天、运行例行任务、与他人互发消息。
```

**Keywords** (44):

```
AI助手,AI团队,聊天,群聊,效率,智能体,例行任务,聊天机器人,语音输入,占星,越南
```

**Description:**

```
你说,Atum 来做。

Atum 是一支懂你的 AI 团队:使用你的工具,把每件事做到底。适用于生活和工作。

口袋里的助手
• 与你专属的助手聊天:提问、交办工作、跟进进度。
• 设置按计划运行的例行任务,轻轻一滑即可暂停。
• 选择助手回答时使用的 AI 模型。
• 不想打字?点按麦克风按钮即可语音输入。

人和助手在一起
• 与他人互发消息,并把助手加入群聊。
• 查看和分享 Drive 中的文件。

应用与发现
• 在 Atum 中直接与 Moon(占星)和 Andy(倾听你的伙伴)等应用聊天。
• 在"发现"中为你的助手寻找宠物。

与 Mac 版 Atum 无缝衔接
• 在 Mac 上中断的对话,可在这里接着继续。
• 通知会显示是谁、在哪里发来的消息。

安全与隐私
• 在聊天中即可举报消息或用户,并屏蔽任何人。
• 推送通知从不包含消息内容;iPhone 会自行从 Atum 的服务器获取内容。
• Atum 仅面向 18 岁及以上的用户。

隐私政策:https://atumplatform.com/privacy
使用条款:https://atumplatform.com/terms
支持:support@atumplatform.com
```

---

## zh-Hant

**Name** (9): keep `Atum: AI 團隊`

**Subtitle** (10): keep

```
你說,Atum 來做
```

**Promotional text** (46):

```
你的 AI 團隊,現已登陸 iPhone。隨時隨地與助理聊天、執行例行任務、與他人互傳訊息。
```

**Keywords** (45):

```
AI助理,AI團隊,聊天,群組,效率,智慧代理,例行任務,聊天機器人,語音輸入,占星,越南
```

**Description:**

```
你說,Atum 來做。

Atum 是一支懂你的 AI 團隊:使用你的工具,把每件事做到底。適用於生活和工作。

口袋裡的助理
• 與你專屬的助理聊天:提問、交辦工作、追蹤進度。
• 設定依排程執行的例行任務,輕輕一滑即可暫停。
• 選擇助理回答時使用的 AI 模型。
• 不想打字?點按麥克風按鈕即可語音輸入。

人和助理在一起
• 與他人互傳訊息,並把助理加入群組聊天。
• 檢視和分享 Drive 中的檔案。

應用程式與探索
• 在 Atum 中直接與 Moon(占星)和 Andy(傾聽你的夥伴)等應用程式聊天。
• 在「探索」中為你的助理尋找寵物。

與 Mac 版 Atum 無縫銜接
• 在 Mac 上中斷的對話,可在這裡接著繼續。
• 通知會顯示是誰、在哪裡傳來的訊息。

安全與隱私
• 在聊天中即可檢舉訊息或使用者,並封鎖任何人。
• 推播通知從不包含訊息內容;iPhone 會自行從 Atum 的伺服器取得內容。
• Atum 僅供 18 歲以上的使用者使用。

隱私權政策:https://atumplatform.com/privacy
使用條款:https://atumplatform.com/terms
支援:support@atumplatform.com
```
