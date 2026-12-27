# Composer voice delivery

Composer voice notes use the Matrix timeline and its persistent send queue.
Before enqueue, the app verifies the room, the current account and session,
applicable AI and transcription consent, protected-memory access and room
encryption. The final check, queue wake and SDK handoff run in one main-actor
turn. Encrypted rooms use Matrix encrypted media and Megolm. In plain rooms
the homeserver receives the Ogg audio in plaintext.

The composer keeps its recording until the SDK accepts the attachment.
A failed join leaves the draft available for retry. After acceptance, the
SDK owns retries and the transaction ID. The staged Ogg supports playback
until the remote echo replaces the local row. Aborting the row releases
the file once ingestion finishes. Older recovery records still expire after
seven days and are purged at sign-out. They are never replayed into a new
queue transaction because the server may already have accepted them.

The Action Button keeps its separate encrypted capture and receipt flow.
The SDK app tests exercise plaintext wire fields and a dropped acknowledgment
across two clients sharing SQLite. The restored client must retry the same PUT,
reuse the uploaded media and notify the Apple bridge.
