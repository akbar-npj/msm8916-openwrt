package main

import (
	"image/color"
	"time"
)

// colorTest shows pure red, green, blue, white and black for two seconds each. If a word and its colour disagree,
// the panel's colour order is wrong (ufi-lcd.main uses lcd-dashboard.main.colour_order: rgb or bgr).
func colorTest(scr *screen) {
	for _, s := range []struct {
		name      string
		col, text color.RGBA
	}{
		{"RED", color.RGBA{255, 0, 0, 255}, color.RGBA{255, 255, 255, 255}},
		{"GREEN", color.RGBA{0, 255, 0, 255}, color.RGBA{0, 0, 0, 255}},
		{"BLUE", color.RGBA{0, 0, 255, 255}, color.RGBA{255, 255, 255, 255}},
		{"WHITE", color.RGBA{255, 255, 255, 255}, color.RGBA{0, 0, 0, 255}},
		{"BLACK", color.RGBA{0, 0, 0, 255}, color.RGBA{255, 255, 255, 255}},
	} {
		c := newCanvas(scr.w, scr.h)
		c.fill(0, 0, scr.w, scr.h, s.col)
		c.textC(fontBig, scr.w/2, scr.h/2+6, s.name, s.text)
		scr.last = nil
		scr.show(c.RGBA)
		light(true)
		time.Sleep(2 * time.Second)
	}
}
