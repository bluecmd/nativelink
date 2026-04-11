#!/bin/sh
# toolchains_protoc does not publish a FreeBSD prebuilt, so shell out to
# the system-installed protoc (`pkg install protobuf`).
exec /usr/local/bin/protoc "$@"
