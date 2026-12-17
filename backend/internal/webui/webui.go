package webui

import (
	"embed"
	"io/fs"
)

//go:embed all:dist
var embeddedDist embed.FS

// FS returns the embedded Flutter Web build filesystem when index.html is
// present, or nil when the binary was built without web assets.
func FS() fs.FS {
	sub, err := fs.Sub(embeddedDist, "dist")
	if err != nil {
		return nil
	}
	f, err := sub.Open("index.html")
	if err != nil {
		return nil
	}
	_ = f.Close()
	return sub
}
