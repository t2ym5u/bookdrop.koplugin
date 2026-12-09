# Changelog

All notable changes to this project will be documented in this file.


## [1.0.4] - 2026-12-09

### Security
- https servers are reached with their certificate and host name checked
  against KOReader's CA list (tls.lua, a copy of Plugin Manager's). Up to
  1.0.3, on KOReader builds whose LuaSec does not check by default, the
  password went to whoever answered (audit 2026-12-08). A server with a
  self-signed, expired or wrong-name certificate is now refused, with a
  message saying why (and a date and time hint). Plain http servers work as
  before.
- Redirects are never left to LuaSocket, which would send the password on to
  any host the server names. A download that is redirected is now followed
  on the same server only (same host and port, or http upgraded to https),
  never from https to http; a redirect elsewhere is refused with a message.
  Up to 1.0.3 no redirect was followed at all.

### Added
- "Trust this server": a server of your own whose certificate cannot be
  checked (self-signed, or reached by its IP address) is refused by
  default. After such a refusal (Check now, Test connection), Book Drop
  offers to trust it: it shows the certificate's SHA-256 fingerprint and,
  once confirmed, accepts that certificate only, for that server only. If
  the certificate changes, the connection is refused again. Menu entry
  "Trusted certificate" to stop trusting it; changing the server address
  forgets it too.

## [1.0.3] - 2026-11-26

### Changed
- Plugin Manager shows this plugin's description in French, Spanish and
  German: its translations are now in i18n_fr.lua, where the catalogue
  (manifest.json) picks them up.

## [1.0.2] - 2026-11-13

### Fixed
- A space typed by mistake before or after the username or password no
  longer makes the server refuse the login.
- "Too many attempts" (HTTP 429) now has its own message instead of a bare
  error code.
- Automatic checks pause after a refused login or a 429, instead of retrying
  every few minutes and keeping the server's block going. They resume when
  the server settings change or a check succeeds.

## [1.0.1] - 2026-11-04

### Changed
- Uses less memory: the sync code loads the first time a check runs, not
  when KOReader starts.

## [1.0.0] - 2026-10-30

### Added
- First release: an asynchronous drop box for books over WebDAV. Books
  dropped into a remote folder are fetched when the reader is online, saved
  locally and removed from the folder.
- Automatic checks after startup and when Wi-Fi connects (at most every
  5 minutes, deferred while a book is open), and a manual *Check now*.
- Safe downloads: `.part` file, size check against the listing and
  `Content-Length`, ZIP check for EPUB/CBZ/DOCX, PDF trailer check, no
  overwrite on name collision, remote `DELETE` only once the book is in
  place; failed deletes are remembered and retried, never re-downloaded.
- Settings: server, credentials, drop folder (created if missing), local
  folder, file types; import from KOReader's Cloud storage; *Test
  connection* with clear error messages; Koofr shortcut and setup help.
- French, Spanish and German translations.
