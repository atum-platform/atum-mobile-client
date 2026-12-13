# Look Pack v1.3 · Integrated app controls

Use the existing `X-Atum-Look-Pack: 1` negotiation and `atum.look-pack/1` wire profile.
The optional field is `apps[].look.panel_appearance` in the catalog and
`descriptor.look.panel_appearance` in the workspace. It sits beside `panel`,
so an app can choose an appearance without art and older readers can keep
their strict artwork decoders. The v1 through v1.2 packs stay frozen.

```json
{"panel_appearance":{"default":"dark","routes":{"home":"light","chat":"automatic"}}}
```

## Publication

Only an app with a matching registered surface may submit this object.
Allow only `default` and `routes`. Supply one or both. Each preference must be
exactly `light`, `dark` or `automatic`. If present, routes contains 1–128
own keys matching the shared AppRouteIdSchema and declared on the app's
panel menu or composer actions, including explicit iOS variants. This does
not authorize any route. Keep route IDs distinct, including parent and child.
The object participates in the existing canonical digest and 16 KiB limit.
Omitting it preserves the existing published bytes. Never add an implicit default.

## Rendering

1. Use the valid value for the current effective route ID. Never match a path,
   URL, slug, parent, prefix or prototype property. Before route selection,
   go straight to the app default.
2. If absent or invalid, use the valid app default. An explicit `automatic`
   at either level follows the outer Atum appearance, including when it
   overrides a fixed default. Ignore unknown fields, invalid individual entries
   and malformed or oversized route maps independently. Ignore the extension
   for gallery publishers.
3. With neither preference, use the existing look rules. Missing look data
   also follows the old fallback. Keep any valid artwork and page base.
4. Light uses dark Atum ink and dark uses light ink. Atum owns controls,
   type, icons, menus, progress, loading, errors and navigation. If the backing
   would compromise contrast, supply a matching opaque Atum surface behind
   controls. Do not override web content or change the outer theme.

Read the current account's validated look for the exact app ID, pack ID,
version and digest before drawing the first frame. Re-resolve synchronously
on switch, back and outer appearance changes. Drop stale results after a
route change and invalidate cached identity on replacement, removal and
account changes. No extra requests, injected CSS or page probes.

## Fixtures

Each submission has a matching published file for a synthetic app with panel
routes `home` and `reports`, an iOS variant `reports-reader` and a composer
action `chat`. Run navigation.json in order with the named cached published
packs. Null expected means legacy. The page-base home case needs a dark
control backing above a white page. Test fallback.json by substituting each
preference into the decoded no-art input before preference parsing. These are
consumer robustness cases only, never signed publications. Older readers must
still render the legacy panel after ignoring the new sibling.
