# Value object registry

This registry records validated values examined in the functional programming audit. The current scope is the TikTok playlist helper. A covered entry has passing construction and reconstruction checks through its consumer. The listing response and the database playlist row carry fields derived from the link.

| ID | Value | Status |
| --- | --- | --- |
| VO-PLAYLIST-001 | [PlaylistLink](../../mac/Playlist/TikTokPlaylist.swift#L14) | Covered |

## VO-PLAYLIST-001 · PlaylistLink

The helper constructs a link from pasted text for listing and from the stored URL for download preparation. It accepts an HTTPS TikTok creator playlist route on the bare, mobile or www host. The link carries a lowercase ASCII handle, a nonempty display name and one to twenty ASCII ID digits. The handle admits letters, digits, underscores and dots. The ID retains leading zeros. The CLI uses the ID as its TikTok playlist key.

Equivalent links produce the same canonical URL and decoded fields. The helper drops surrounding whitespace, sharing parameters, fragments and a trailing slash, and emits the www host. Escaped delimiters inside the display name remain data. For example, A%2FB and A%252FB represent different names. Encoded separators between route components, numeric port overrides, credentials and non-ASCII handle letters fail validation. No consumer hashes or orders link values.

The regression probe covers normalization, malformed input, URL reconstruction, the Referer and the serialized listing. Database coverage includes owner continuity when the listing is empty. On first import the pasted link supplies the only owner information for an empty playlist. [Probe](../../tests/PlaylistProbe.swift#L126) · [Catalog test](../../cli/src/tiktok/playlist.rs#L1762) · [Audit findings](../audits/functional-programming/review.md#playlist-link-identity-at-2d3cbdd)
