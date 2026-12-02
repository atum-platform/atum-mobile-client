# REL-DEL: account deletion wording

Owner decision, 1 Dec 2026: "go with your recommendations on all". The
deletion wording was waiting on legal review; the owner delegated it to this
lane. The rule was: say only what the server actually does, keep it plain,
calm and short, and show no economic math (no Proton paid/bonus split, no
exchange rates).

Source of truth for server behaviour: atum-platform `origin/main`
(`06ed82f4` and later), `spec/account-deletion/v1/README.md` §3–§5,
`spec/account-deletion/d1-native-profile.md`,
`apps/shell/src/lib/account-deletion.ts` and
`docs/operations/account-deletion.md`.

## The seven legal-review keys

The desktop export marks seven deletion keys as waiting on legal review
(atum-desktop `apps/desktop/src/matrix/mobile-copy.ts`, the note above
`deletionTimeline`). Each one was checked against the server:

| Key | Decision | Why |
| --- | --- | --- |
| `src.matrix.mobile-copy.mobilePhoneCopy.deletionHelp` | **Reworded** | The export says "Required billing records may be retained". The server keeps more than billing records: AI usage records, deletion receipts, app-message records and short-lived logs and backups (§5). |
| `src.matrix.mobile-copy.mobilePhoneCopy.deletionConfirmBody` | **Reworded** | When the server accepts the request, it ends **every** session on every device, not only this phone. It locks the MAS user and finishes all OAuth2 and compatibility sessions before it answers `202` (D1 profile, "Request-time Matrix fence"). There is no grace period and no cancel (OPEN-2: none). |
| `src.matrix.mobile-device-copy.mobileDeviceCopy.deletionRows0Detail` | **Reworded** | The export lists 4 of the 12 deleted categories. The server also deletes sign-in links, synced assistant memory, knowledge, skills, pets, app links, devices and push, and linked usage data (`DELETION_DISCLOSURE.deleted`). |
| `src.matrix.mobile-device-copy.mobileDeviceCopy.deletionRows1Detail` | Approved as exported | Matches every retained row in §5, with the same periods. |
| `src.matrix.mobile-device-copy.mobileDeviceCopy.deletionRows2Detail` | Approved as exported | Matches Terms §12 and contract §3.1: refund first, Apple handles App Store refunds, and the remaining Protons end. |
| `src.matrix.mobile-copy.mobilePhoneCopy.deletionRefundEligible` | Approved as exported | Shown only when the server reports `refundEligible`. |
| `src.matrix.mobile-copy.mobilePhoneCopy.deletionRefundAction` | Approved as exported | Opens `mailto:support@atumplatform.com`, as contract §3.1 specifies. |

The three reworded keys are phone-side overrides in
`ios/Sources/AtumNativeAPI/AccountDeletionPendingCopy.swift`. Unlike other
pending copy, they take precedence over the export, because the exported
value is the draft from before approval. Once the next `export:mobile`
carries this text, remove the matching entry. `ios/Vendor/AtumDesign` was not
edited by hand.

## Reworded text, all five locales

### `deletionHelp`

| Locale | Text |
| --- | --- |
| en | Your account and personal content will be deleted. Some records are kept, as listed below. |
| vi | Tài khoản và nội dung cá nhân của bạn sẽ bị xóa. Một số hồ sơ được giữ lại như liệt kê bên dưới. |
| ja | アカウントと個人コンテンツは削除されます。一部の記録は、下記のとおり保持されます。 |
| zh | 你的账号和个人内容将被删除。部分记录会按下方所列保留。 |
| zh-Hant | 你的帳號和個人內容將被刪除。部分記錄會按下方所列保留。 |

### `deletionConfirmBody`

| Locale | Text |
| --- | --- |
| en | This can’t be undone. You’ll be signed out on all your devices and won’t be able to sign in to this account again. Everything under “To be deleted” will be deleted, and what’s listed under “Retained” is kept as described. |
| vi | Bạn không thể hoàn tác. Bạn sẽ bị đăng xuất trên mọi thiết bị và không thể đăng nhập lại vào tài khoản này. Mọi mục trong “Nội dung sẽ xóa” sẽ bị xóa, còn các mục trong “Nội dung được giữ” được giữ lại như đã nêu. |
| ja | この操作は取り消せません。すべてのデバイスでサインアウトされ、このアカウントには二度とサインインできなくなります。「削除される項目」の内容は削除され、「保持される項目」の内容は記載のとおり保持されます。 |
| zh | 此操作无法撤销。你将在所有设备上被退出登录，并且无法再登录此账号。“将删除的内容”中列出的内容将被删除，“保留的内容”中列出的内容会按说明保留。 |
| zh-Hant | 此操作無法復原。你將在所有裝置上被登出，並且無法再登入此帳號。「將刪除的內容」中列出的內容將被刪除，「保留的內容」中列出的內容會按說明保留。 |

### `deletionRows0Detail` ("To be deleted")

| Locale | Text |
| --- | --- |
| en | Your account, profile and sign-in links; your chats and encrypted key backup on our servers; your Atum Drive files; your assistants with their synced memory and knowledge; your skills, pets and app links; your cloud workspace; your devices and notifications; and usage data linked to you. |
| vi | Tài khoản, hồ sơ và liên kết đăng nhập; cuộc trò chuyện và bản sao lưu khóa mã hóa trên máy chủ; tệp trong Atum Drive; trợ lý cùng bộ nhớ đã đồng bộ và kiến thức của chúng; kỹ năng, thú cưng và liên kết ứng dụng; không gian đám mây; thiết bị và thông báo; và dữ liệu sử dụng gắn với bạn. |
| ja | アカウント、プロフィール、サインイン連携。サーバー上のチャットと暗号化された鍵のバックアップ。Atum Driveのファイル。アシスタントと、同期されたメモリーやナレッジ。スキル、ペット、アプリ連携。クラウドワークスペース。デバイスと通知。あなたに紐づく利用データ。 |
| zh | 帐户、个人资料和登录关联；服务器上的聊天记录和加密密钥备份；Atum Drive 文件；你的助理及其同步的记忆和知识；技能、宠物和应用关联；云端工作区；设备和通知；以及与你关联的使用数据。 |
| zh-Hant | 帳戶、個人資料和登入連結；伺服器上的聊天記錄和加密金鑰備份；Atum Drive 檔案；你的助理及其同步的記憶和知識；技能、寵物和應用程式連結；雲端工作區；裝置和通知；以及與你相關的使用資料。 |

The ja, zh and zh-Hant text was written for the phone and still needs a
native copy review. The vi text reuses the exported terms.

## Other strings the flow uses

All of these come from the pinned export unchanged:

- `mobilePhoneCopy`: `deletionTitle`, `deletionTimeline`, `deletionBalance`,
  `deletionBlockedTitle`, `deletionReauthWrongAccount`, `deletionSubmitting`,
  `deletionUnconfirmed`, `deletionAlreadyRequested`, `deletionRateLimited`,
  `deletionFailed`, `deletionStatusFailed`, `deletionCompletesBy`,
  `deletionCheckProgress`, `deletionProgressCheckFailed`,
  `deletionCompleteBody`, `deletionContact` and `retry`.
- `mobileDeviceCopy`: the `deletionRows*Label` keys,
  `deletionActionsDeletionReauthLabel`, the `deletionReauth*` keys, the
  `deletionProgress*` keys and the `deletionStates*` blocker lines.

`deletionBalance` shows only the total balance in whole Protons. The total is
the server's `availableMicroProtons` floored to whole Protons; the paid/bonus
split and exchange rates never appear. The flow adds no new phone-only keys.

## Export to desktop

To move this wording into the shared catalog, replace the three English
values in atum-desktop `mobile-copy.ts` (`deletionHelp`,
`deletionConfirmBody`) and `mobile-device-copy.ts` (`deletionRows0Detail`)
with the text above, along with their four translations. Then remove the
legal-review note for these keys, re-export, re-pin the client, and delete
the matching entries from `AccountDeletionPendingCopy`.
