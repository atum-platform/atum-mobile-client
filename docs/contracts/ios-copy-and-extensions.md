# iOS copy and extension contracts

AtumCopy loads the vendored contract on first use, including plain text.
A choice can be encoded entirely in a key, so inspecting placeholders
cannot establish arity. Release and Debug validate the same arguments.
LiveDesign negotiates supported language tags before lookup. The catalog
API rejects unsupported locales and missing keys.

The binary locale cache is disposable. Each file belongs to one catalog
hash and locale. Invalid magic, checksum, length or record count results
in a catalog read. Successful atomic writes prune older hash files.
For a catalog refresh, compare every localization and plural with JSONDecoder,
then check the rendered UTF-8 output for choices and exact numeric branches.

Notification thumbnails use uncached ImageIO sources, apply orientation
and decode at a maximum of 192 pixels per side from at most 4 MiB of data.
The output dimensions bound the pixel buffer. Measure peak process memory
separately on a device, including the decoder and notification SDK.
