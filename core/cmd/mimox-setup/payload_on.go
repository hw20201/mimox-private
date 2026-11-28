//go:build payload

package main

import _ "embed"

// The release folder, zipped (tools/build_installer.ps1 puts it here).
//
//go:embed payload.zip
var payload []byte
