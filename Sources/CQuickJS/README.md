# CQuickJS

This SwiftPM C target vendors the minimal embeddable engine from
[quickjs-ng](https://github.com/quickjs-ng/quickjs) release `v0.18.0` (November 1, 2026), commit
`d7215b0ad3fc2c562e8317fd9bca058fd4863804`. The source archive is
`https://github.com/quickjs-ng/quickjs/archive/refs/tags/v0.18.0.tar.gz` with SHA-256
`28bcd89aa3683fd2a946537e5ce3f11cc46b5cbf3383c7561aaef3df5ff9f1dd`.

The target retains the four upstream engine translation units, 14 required headers, and the upstream MIT license: 19
vendored files totaling 2,830,299 bytes. It intentionally excludes the `qjs`/`qjsc` CLIs, REPL, libc modules, examples,
tests, and build-system files. The sources are unmodified; SwiftPM compile definitions and linker settings live in
`Package.swift`.

Run `Scripts/regenerate-quickjs-vendor.sh check` to verify the checked-in files or
`Scripts/regenerate-quickjs-vendor.sh write` to download, checksum, and re-stage them.
