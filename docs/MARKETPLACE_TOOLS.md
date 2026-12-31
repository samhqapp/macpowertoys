# Build and share a MacPowerToys tool

MacPowerToys plugins are independent macOS apps listed in Marketplace. A tool
can be written in Swift, Rust, or any language that produces a macOS `.app`
bundle. MacPowerToys does not load tool code or metric plugins.

1. Build a working app bundle with a unique bundle identifier. Include the
   architectures you intend to list. A Rust app can use a Rust macOS GUI
   framework; the host only needs its finished `.app` bundle.
2. Sign and notarize the complete app with your Developer ID. Put exactly one
   `.app` at the root of a ZIP archive and publish the ZIP over HTTPS, such as
   a GitHub Release asset.
3. Calculate the archive SHA-256 and create a catalog from
   [the valid example](marketplace/valid-catalog.json). Replace its
   example values with your tool's ID, name, description, icon URL, version,
   build, minimum versions, archive URL, SHA-256, bundle ID, signing Team ID,
   and architectures. The [schema](../marketplace.schema.json) defines every
   field and the supported categories. Increase `build` for each update.
4. Publish the catalog JSON at any https URL, such as a raw GitHub URL. A URL
   with a query (`?token=`) works, but never syncs to iCloud. In MacPowerToys, open
   Settings > Marketplace, paste that URL into Add Source, then install the
   tool. Share the catalog URL with other users so they can add the same source.

Marketplace checks the archive hash, app bundle ID, signing Team ID, and
notarization before installation. Keep credentials and private data inside
your tool. The optional `settingsSync.keys` list is only for preferences that
are safe to sync through the host's allowlist.

The optional `price` shows what your tool costs, such as "$12.00/yr".
Marketplace takes no payment: sell the tool on your own site. Without a
`price`, Marketplace shows "No price". A price of 0 cents shows "Free".

## What Remove takes

Remove quits your tool and moves the app to the Trash, with the data folder that
Marketplace made for it and what belongs to its bundle ID: preferences,
`Application Support`, caches, logs, web data, saved window state, and launch
agents whose label starts with the bundle ID. The same goes for a helper app
inside it, when its bundle ID is the tool's own plus a dot and more, such as
`com.example.tool.agent` in `com.example.tool`. So keep your tool's data under
its bundle ID. Documents, sandbox containers, and changes to other apps stay on
the Mac. The Remove sheet says both before anything happens.
