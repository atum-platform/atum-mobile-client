# Preserve app-message line breaks

The iOS timeline passes both Bot API formatted bodies and the clean HTML of
rich messages to MatrixHTML.parseBotAPI. That profile deliberately collapsed
literal newlines into spaces. Apps that emit inline HTML with newline-delimited
bullets consequently showed the next bold heading at the end of the previous
sentence. The other Matrix HTML profile already supports these breaks.

Enable that same behavior for the Bot API profile, preserving its separate
size and nesting limits, fallback and link checks. No app-specific detection,
bullet substitution, network change or message rewrite. Normal horizontal
spacing still collapses. A line ending immediately after an explicit break
does not introduce another blank line.

An offline formatter exercise produced the synthetic two-bullet test input.
The old converter flattened it into one line and failed all three newline
cases. Tests cover the final bubble blocks, paragraph spacing, inline style,
LF, CRLF, CR and explicit breaks. Updated the former single-line golden to
require two lines while retaining the exact styled-text assertion.

The complete Swift package run passed with no failures, including all 35
rich-text tests. Installed iPhone verification is pending.
