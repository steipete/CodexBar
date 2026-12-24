# CZstd

Decode-only [Zstandard v1.6.0](https://github.com/meta/zstd/releases/tag/v1.6.0), under the
upstream BSD license in LICENSE. The facebook/zstd repository now redirects to meta/zstd.
Download https://codeload.github.com/meta/zstd/tar.gz/refs/tags/v1.6.0
(SHA-256 `289bb207935e5b4f241239f9832e665fa6b9636c3f87f479e125371e13842b8e`).

In the extracted tree run `cd build/single_file_libs && sh create_single_file_decoder.sh`.
Copy the resulting unmodified zstddeclib.c as zstddeclib.inc
(SHA-256 `4cfed1bbf0c884e2974c6a1229f22f9ed9e9181254bae6208e3844c579437b6c`) and
the root LICENSE. The amalgamation excludes compression, dictionary building, legacy
frames and assembly. CZstd.c includes it once and exposes only a streaming reader
for a single frame on a borrowed regular-file descriptor. No system zstd is needed.
