package main

import (
	"image/color"
	"time"
)

// Two themes: the cream light one (draw.go) and a dark one for night. Only the surfaces and the plain text change:
// the accent colours are cards with white text on them and read well on either background.
type surfaces struct{ bg, tile, line, fg, dim color.RGBA }

var (
	themeLight = surfaces{
		bg: color.RGBA{246, 238, 218, 255}, tile: color.RGBA{235, 224, 198, 255}, line: color.RGBA{212, 198, 168, 255},
		fg: color.RGBA{40, 34, 28, 255}, dim: color.RGBA{105, 92, 75, 255},
	}
	themeDark = surfaces{
		bg: color.RGBA{12, 16, 22, 255}, tile: color.RGBA{28, 34, 44, 255}, line: color.RGBA{56, 64, 78, 255},
		fg: color.RGBA{234, 238, 244, 255}, dim: color.RGBA{150, 160, 176, 255},
	}
)

// themeDarkNow says whether the dark theme is on: always, never, or by the clock (dark_from..dark_to, local hours).
func themeDarkNow(mode string, from, to int, now time.Time) bool {
	switch mode {
	case "dark":
		return true
	case "auto":
		h := now.Hour()
		if from == to {
			return false
		}
		if from < to {
			return h >= from && h < to
		}
		return h >= from || h < to
	}
	return false
}

func applyTheme() {
	s := themeLight
	if themeDarkNow(cfg.theme, cfg.darkFrom, cfg.darkTo, time.Now()) {
		s = themeDark
	}
	colBG, colTile, colLine, colFG, colDim = s.bg, s.tile, s.line, s.fg, s.dim
}
