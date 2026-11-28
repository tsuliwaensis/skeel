# Skeel

Skeel is a native macOS browser for Amazon S3 based on [BucketDock](https://github.com/bucketdock/bucketdock).

## Features

### Connections
- Skeel starts disconnected. Enable **Settings → Startup → Remember previous connection** to reopen the last connection, bucket, and folder on launch.
- **Multiple S3 Accounts**: Use **+** in the sidebar to add a connection. To remove one, select it, click **−**, and confirm. Right-click a connection to edit it.
- **Connection Testing**: Validate credentials and bucket access before saving a profile.
- **Bucket-Scoped Credentials**: Specify allowed bucket names when using restricted IAM credentials.
- **Keychain Storage**: Keep secret access keys securely stored in the macOS Keychain.

### Browsing & Navigation
- **Bucket list**: Use **Filter buckets** to find buckets by name. The list shows **Bucket Name** and **Last Modified** using the bucket timestamp supplied by S3. A dash means the timestamp is unavailable.
- **New buckets**: Choose **New Bucket…** in the bucket toolbar to create a bucket in the connection’s region.
- **Sorting**: Click a column heading to sort, or choose an object column from **View → Sort By**. Skeel restores the bucket and object sort orders on launch and keeps folders first at each level.
- **Fonts**: In **Skeel → Settings…**, choose a font and size for sidebar items, sidebar headers, main window content, and column headers. Sidebar headers follow the sidebar font and size until you customize them.
- **Connections & Buckets Sidebar**: Switch effortlessly between saved S3 accounts and their buckets.
- **Finder-Style Exploration**: Expand folders inline in the object table or open them to navigate deeper, with Back and Forward toolbar history.
- **Filter, Sort & Customize**: Filter object listings instantly, sort by name, type, storage class, size, or modified date, and resize columns to fit your workflow.
- **Keyboard & Selection Tools**: Multi-select items, jump to entries with type-to-select, calculate folder sizes on demand, and use the toolbar above the object list or the right-click menu to act on the selection.

### Uploads, Downloads & Transfer Queue
- **Flexible Uploads**: Upload individual files or entire folders from the toolbar, menu bar, or by dropping items directly from Finder onto the object listing.
- **Downloads & Finder Drag-Out**: Save single files, multi-object selections, or full folders locally, or drag an item's icon straight out of Skeel into Finder.
- **Background Transfer Queue**: Monitor uploads, downloads, copies, moves, deletes, and restores in a collapsible Transfers pane with progress indicators, cancel and retry controls, completion alerts, and **Reveal in Finder** for finished downloads.

### Object Operations & Previews
- **Copy URL**: Copy an unsigned regional S3 URL for one object. Skeel requires a public bucket policy, checks Block Public Access, and requires a public-read object ACL when ACLs are enabled. It verifies an anonymous read of the exact object before copying the URL.
- **Change Storage Class**: Select a file and choose **Change Storage Class…** from the toolbar or right-click menu. Pick a destination class and choose whether to preserve metadata and tags. Both are preserved by default.
- **Built-In Previews**: Inspect images, PDFs, text files, audio, video, and other formats using native viewers and Quick Look without leaving the app.
- **Organize & Transfer Across Accounts**: Create folders, rename objects, and copy or move files and folders across prefixes, buckets, or even different S3 connections using an interactive destination tree picker.
- **Sharing Links**: Select an object and choose **Create Sharing Link…** to generate and copy a download link valid for 1, 3, 5, or 7 days. The default is 3 days. For an archived object, choose **Yes** to open the Restore dialog.
- **Metadata & Headers**: View object properties in **Get Info**, edit standard HTTP headers (`Content-Type`, `Cache-Control`, `Content-Disposition`, `Content-Encoding`, `Content-Language`) and custom user metadata, and safely delete objects with a key-by-key confirmation list.

### Archive & Glacier Restores
- **Single & Recursive Restores**: Restore individual archived objects, multi-selections, or entire folders from Glacier Flexible Retrieval, Glacier Deep Archive, and Intelligent-Tiering archive tiers.
- **Pre-Flight Scan & Options**: Preview the exact count and total size of objects to be restored, choose an eligible retrieval tier (**Expedited**, **Standard**, or **Bulk**), and set an availability duration (1–90 days, or return-to-frequent-access for Intelligent-Tiering).
- **Persistent Progress & Notifications**: The Storage Class column shows the estimated time remaining for restores requested in Skeel and updates every minute. Use **Get Info** to check the estimated ready time or extend an active restore window. Skeel sends a macOS notification when a restore finishes, even after an app restart.

## Why "Skeel"
*skeel* (n.) (ˈskēl), a wooden pail, bucket, or tub.

## License

Released under [Apache License, Version 2.0](./LICENSE). See [THIRD_PARTY_NOTICES](./THIRD_PARTY_NOTICES) for third-party dependency attributions.
