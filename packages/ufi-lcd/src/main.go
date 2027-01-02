package main

// ufi-lcd: the kstick-router status screen for OpenWrt on the HM-MIFIB-V18 (mifid, 128x128 ST7735S on fb0).
//
// It owns the screen, the backlight and the PMIC power key. The stock lcd-dashboard, lcd-control and
// pwrkey-monitor services must not run next to it (the init script takes care of that): pwrkey-monitor reboots
// on a double press, which would fire while paging through the dashboards.
//
//	short press   next dashboard; only wakes the screen when it is off
//	hold 3 s      power off, or reboot while on the charger (a PM8916 board on VBUS powers up again anyway)

import (
	"encoding/binary"
	"fmt"
	"image"
	"image/color"
	"io"
	"log"
	"math"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

const (
	backlight = "/sys/class/backlight/backlight-lcd/"
	holdShow  = 700 * time.Millisecond
	doubleGap = 320 * time.Millisecond // two short presses within this: previous dashboard
	smsShow   = 25 * time.Second       // how long a new message stays on the screen
	holdOff   = 3 * time.Second
)

var cfg struct {
	sleep      time.Duration
	brightness int
	rgb        bool
	invert     bool   // the panel shows negative colours: send them inverted
	theme      string // light, dark or auto
	darkFrom   int    // auto: dark from this hour
	darkTo     int    // until this hour
	rotation   int
	pages      []int
	start      int // index in pages of the dashboard shown when the screen wakes, -1 = where it was
	city       string
	lat, lon   float64
}

var pageNames = map[string]int{"clock": 0, "network": 1, "address": 2, "system": 3, "wifi": 4, "air": lcdAQIPage, "cell": lcdCellPage, "signal": lcdSignalPage, "phone": lcdPhonePage, "gps": lcdGPSPage}

// startIndex: where in pages the dashboard called name is; -1 when it is empty or not among the pages.
func startIndex(pages []int, name string) int {
	if p, ok := pageNames[strings.TrimSpace(name)]; ok {
		for i, q := range pages {
			if q == p {
				return i
			}
		}
	}
	return -1
}

func parsePages(s string) []int {
	var out []int
	for _, f := range strings.Fields(s) {
		if p, ok := pageNames[f]; ok {
			out = append(out, p)
		}
	}
	if len(out) == 0 {
		return []int{0, 1, 2, 3, 4, 5, 6, 7}
	}
	return out
}

func loadConfig() {
	cfg.sleep = time.Duration(uciInt("ufi-lcd.main.sleep", 15, 0, 3600)) * time.Second
	cfg.brightness = uciInt("ufi-lcd.main.brightness", 8, 1, 255)
	if m, err := strconv.Atoi(readTrim(backlight + "max_brightness")); err == nil && cfg.brightness > m {
		cfg.brightness = m
	}
	// panel wiring: shared with the stock dashboard
	cfg.rgb = uciGet("ufi-lcd.main.colour_order", uciGet("lcd-dashboard.main.colour_order", "bgr")) == "rgb"
	cfg.invert = uciGet("ufi-lcd.main.invert", "0") == "1"
	cfg.theme = uciGet("ufi-lcd.main.theme", "light")
	cfg.darkFrom = uciInt("ufi-lcd.main.dark_from", 20, 0, 23)
	cfg.darkTo = uciInt("ufi-lcd.main.dark_to", 7, 0, 23)
	cfg.rotation = uciInt("lcd-dashboard.main.rotation", 0, 0, 270)
	cfg.pages = parsePages(uciGet("ufi-lcd.main.pages", ""))
	cfg.start = startIndex(cfg.pages, uciGet("ufi-lcd.main.start_page", ""))
	cfg.city = uciGet("ufi-lcd.main.city", "")
	// No default place: without latitude and longitude the air page asks for them and fetches nothing.
	coord := func(k string, lim float64) float64 {
		v, err := strconv.ParseFloat(uciGet("ufi-lcd.main."+k, ""), 64)
		if err != nil || !(v >= -lim && v <= lim) {
			return math.NaN()
		}
		return v
	}
	cfg.lat, cfg.lon = coord("latitude", 90), coord("longitude", 180)
}

// ---- framebuffer

type screen struct {
	f            *os.File
	w, h, stride int
	last         []byte
	at           time.Time
}

func openScreen() (*screen, error) {
	f, err := os.OpenFile("/dev/fb0", os.O_RDWR, 0)
	if err != nil {
		return nil, err
	}
	s := &screen{f: f}
	fmt.Sscanf(readTrim("/sys/class/graphics/fb0/virtual_size"), "%d,%d", &s.w, &s.h)
	s.stride, _ = strconv.Atoi(readTrim("/sys/class/graphics/fb0/stride"))
	if bpp := readTrim("/sys/class/graphics/fb0/bits_per_pixel"); bpp != "32" || s.w != 128 || s.h < 128 || s.stride < s.w*4 {
		f.Close()
		return nil, fmt.Errorf("unsupported framebuffer %dx%d stride %d, %s bpp", s.w, s.h, s.stride, bpp)
	}
	s.h = 128
	return s, nil
}

func pixelBytes(c color.RGBA, rgb bool) [4]byte {
	if cfg.invert {
		c.R, c.G, c.B = 255-c.R, 255-c.G, 255-c.B
	}
	if rgb {
		return [4]byte{c.B, c.G, c.R, 0}
	}
	return [4]byte{c.R, c.G, c.B, 0}
}

func frame(img *image.RGBA, w, h, stride, rotation int, rgb bool) []byte {
	buf := make([]byte, stride*h)
	inv := byte(0)
	if cfg.invert {
		inv = 0xff
	}
	if rotation == 0 { // the usual case: one straight pass over the rows
		for y := 0; y < h; y++ {
			src := img.Pix[y*img.Stride : y*img.Stride+w*4]
			dst := buf[y*stride : y*stride+w*4]
			if rgb {
				for x := 0; x < len(src); x += 4 {
					dst[x], dst[x+1], dst[x+2] = src[x+2]^inv, src[x+1]^inv, src[x]^inv
				}
			} else {
				for x := 0; x < len(src); x += 4 {
					dst[x], dst[x+1], dst[x+2] = src[x]^inv, src[x+1]^inv, src[x+2]^inv
				}
			}
		}
		return buf
	}
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			px, py := x, y
			switch rotation {
			case 90:
				px, py = h-1-y, x
			case 180:
				px, py = w-1-x, h-1-y
			case 270:
				px, py = y, w-1-x
			}
			p := pixelBytes(img.RGBAAt(x, y), rgb)
			copy(buf[py*stride+px*4:], p[:])
		}
	}
	return buf
}

// show writes the picture if it changed, and at least every 5 s in case the kernel console wrote over it.
func (s *screen) show(img *image.RGBA) error {
	buf := frame(img, s.w, s.h, s.stride, cfg.rotation, cfg.rgb)
	if string(buf) == string(s.last) && time.Since(s.at) < 5*time.Second {
		return nil
	}
	if _, err := s.f.WriteAt(buf, 0); err != nil {
		return err
	}
	// flush like the stock dashboard does
	var vinfo [160]byte // struct fb_var_screeninfo
	p := uintptr(unsafe.Pointer(&vinfo[0]))
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, s.f.Fd(), 0x4600, p); e == 0 { // FBIOGET_VSCREENINFO
		syscall.Syscall(syscall.SYS_IOCTL, s.f.Fd(), 0x4606, p) // FBIOPAN_DISPLAY
	}
	s.last, s.at = buf, time.Now()
	return nil
}

func hideCursor() {
	os.WriteFile("/sys/class/graphics/fbcon/cursor_blink", []byte("0"), 0o644)
	if f, err := os.OpenFile("/dev/tty0", os.O_WRONLY, 0); err == nil {
		f.WriteString("\x1b[?25l")
		f.Close()
	}
}

func light(on bool) {
	v := 0
	if on {
		v = cfg.brightness
	}
	if err := os.WriteFile(backlight+"brightness", []byte(strconv.Itoa(v)), 0o644); err != nil {
		log.Printf("backlight: %v", err)
	}
}

// ---- power key

// keyEvent decodes one struct input_event (24 bytes on arm64); only KEY_POWER press and release count.
func keyEvent(ev []byte) (down, ok bool) {
	typ, code, val := binary.LittleEndian.Uint16(ev[16:]), binary.LittleEndian.Uint16(ev[18:]), int32(binary.LittleEndian.Uint32(ev[20:]))
	return val == 1, typ == 1 && code == 116 && (val == 0 || val == 1)
}

func powerKey(ch chan<- bool) {
	warned := false
	for {
		ds, _ := filepath.Glob("/sys/class/input/event*")
		for _, d := range ds {
			if readTrim(d+"/device/name") != "pm8941_pwrkey" {
				continue
			}
			f, err := os.Open("/dev/input/" + filepath.Base(d))
			if err != nil {
				log.Printf("power key: %v", err)
				continue
			}
			log.Printf("power key: %s", f.Name())
			ev := make([]byte, 24)
			for {
				if _, err := io.ReadFull(f, ev); err != nil {
					break
				}
				if down, ok := keyEvent(ev); ok {
					ch <- down
				}
			}
			f.Close()
		}
		if len(ds) == 0 && !warned {
			log.Printf("power key: no input device yet")
			warned = true
		}
		time.Sleep(2 * time.Second)
	}
}

// ---- clock

// parseZone turns the output of `date +%z` into a zone. Go cannot read OpenWrt's /etc/TZ (a POSIX TZ string).
func parseZone(z string) *time.Location {
	t, err := time.Parse("-0700", strings.TrimSpace(z))
	if err != nil {
		return time.UTC
	}
	_, off := t.Zone()
	return time.FixedZone("", off)
}

// ---- main loop

// ui is the button and sleep logic, kept free of hardware so it can be tested.
type ui struct {
	awake     bool
	idx       int
	lastPress time.Time
	holdSince time.Time
	pressWoke bool
	overlay   bool // a call is on the screen: a short press puts it away instead of paging
	dismissed bool
	pending   time.Time // a short press waits here: a second one within doubleGap means "back"
	smsOn     bool      // the new-message pop-up is on the screen: a short press closes it
	smsGone   bool
}

func (u *ui) wake(now time.Time) {
	if !u.awake && cfg.start >= 0 { // coming back from sleep: always begin on the chosen dashboard
		u.idx = cfg.start
	}
	u.awake, u.lastPress = true, now
}

func (u *ui) key(down bool, now time.Time, pages int) {
	if down {
		u.pressWoke = !u.awake
		u.wake(now)
		u.holdSince = now
		return
	}
	if !u.holdSince.IsZero() && now.Sub(u.holdSince) < holdShow && !u.pressWoke {
		switch {
		case u.overlay:
			u.dismissed = true
		case u.smsOn:
			u.smsGone = true
		case !u.pending.IsZero() && now.Sub(u.pending) < doubleGap:
			u.idx = (u.idx + pages - 1) % pages // second press: back
			u.pending = time.Time{}
		default:
			u.pending = now // next dashboard, unless a second press follows
		}
	}
	u.holdSince = time.Time{}
	u.wake(now)
}

// settle turns a short press that nobody followed into "next dashboard".
func (u *ui) settle(now time.Time, pages int) {
	if !u.pending.IsZero() && now.Sub(u.pending) >= doubleGap {
		u.idx = (u.idx + 1) % pages
		u.pending = time.Time{}
	}
}

func (u *ui) tick(now time.Time, sleep time.Duration) (held time.Duration) {
	if !u.holdSince.IsZero() {
		u.lastPress = now
		return now.Sub(u.holdSince)
	}
	if u.awake && sleep > 0 && now.Sub(u.lastPress) > sleep {
		u.awake = false
	}
	return 0
}

func main() {
	log.SetFlags(0)
	loadConfig()
	startProfile()
	scr, err := openScreen()
	if err != nil {
		log.Fatalf("%v", err)
	}
	hideCursor()
	if len(os.Args) > 1 && os.Args[1] == "--splash" { // one picture early at boot, then exit
		if err := scr.show(renderBoot(0.6, bootState{}, scr.w, scr.h)); err != nil {
			log.Fatalf("framebuffer: %v", err)
		}
		light(true)
		return
	}
	freeConsole()
	if len(os.Args) > 1 && os.Args[1] == "--colortest" { // solid colours with their names: tells a wrong colour order of the panel at a glance
		cfg.invert = os.Getenv("UFI_INVERT") == "1"
		cfg.rgb = os.Getenv("UFI_ORDER") == "rgb"
		colorTest(scr)
		return
	}
	if len(os.Args) > 1 && os.Args[1] == "--boot" {
		bootLoop(scr)
		return
	}
	// One dashboards process only: two of them would draw over each other on the same framebuffer.
	// The boot animation (--boot) and the one-shot splash are not affected.
	if err := lockDashboards(); err != nil {
		log.Fatalf("%v", err)
	}
	os.WriteFile(bootDone, nil, 0o644) // the animation stops before its next frame
	time.Sleep(300 * time.Millisecond)
	keys := make(chan bool, 8)
	go powerKey(keys)
	go smsLoop()
	go gpsLoop()
	go modemLoop()
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT)

	u := &ui{}
	u.wake(time.Now())
	lit := false
	var data lcdData
	var dataAt time.Time
	shownPage, usb, first := -1, false, true
	var usbAt, zoneAt time.Time
	zone := time.UTC
	callKey := ""
	seenSMS, smsReady := map[string]bool{}, false
	var toast sms
	var toastAt, smsAt time.Time
	log.Printf("started: %dx%d, %d dashboards, sleep %v", scr.w, scr.h, len(cfg.pages), cfg.sleep)
	for {
		// One refresh a second is enough for the dashboards, the clock and the call timer; only the power-off
		// animation needs 5 a second. Key presses wake the loop at once through keys.
		step := time.Second
		if !u.holdSince.IsZero() {
			step = 200 * time.Millisecond
		}
		tickC := time.After(step)
		var pendC <-chan time.Time
		if !u.pending.IsZero() {
			pendC = time.After(max(doubleGap-time.Since(u.pending), time.Millisecond))
		}
		select {
		case <-pendC:
		case <-stop:
			light(true) // leave a lit screen for whatever comes next
			return
		case down := <-keys:
			u.key(down, time.Now(), len(cfg.pages))
		case <-tickC:
		}
		now := time.Now()
		u.settle(now, len(cfg.pages))
		if now.Sub(smsAt) >= time.Second { // a message that arrives while the panel runs pops up; the old ones do not
			smsAt = now
			msgs := readSMS(smsKeep)
			for i := len(msgs) - 1; i >= 0; i-- {
				if !seenSMS[msgs[i].ID] {
					seenSMS[msgs[i].ID] = true
					if smsReady {
						toast, toastAt, u.smsGone = msgs[i], now, false
						u.wake(now)
					}
				}
			}
			smsReady = true
		}
		u.smsOn = toast.ID != "" && !u.smsGone && now.Sub(toastAt) < smsShow
		if u.smsOn {
			u.lastPress = now // stay lit while it is shown
		}
		if now.Sub(usbAt) >= time.Second { // plugging the charger in or out wakes the screen
			usbAt = now
			_, _, on := battery()
			if !first && on != usb {
				u.wake(now)
			}
			usb, first = on, false
		}
		call := readCall(now)
		if key := call.State + call.Number; key != callKey { // a new call, or its state changed
			callKey, u.dismissed = key, false
			u.wake(now)
		}
		u.overlay = call.State != "" && !u.dismissed
		if u.overlay && call.ringing() {
			u.lastPress = now // stay on while it rings
		}
		held := u.tick(now, cfg.sleep)
		if !u.awake {
			if lit {
				light(false)
				lit = false
			}
			continue
		}
		if zoneAt.IsZero() || now.Sub(zoneAt) >= time.Minute { // time-sync may set the zone after boot
			zone, zoneAt = parseZone(run(3*time.Second, "date", "+%z")), now
		}
		title, cmd := "Hold to power off", "/sbin/poweroff"
		if usb {
			title, cmd = "Hold to reboot", "/sbin/reboot"
		}
		var img *image.RGBA
		switch {
		case held >= holdOff:
			scr.last = nil
			scr.show(lcdRenderPowerOff(1, title, scr.w, scr.h))
			log.Printf("power key held: %s", cmd)
			syscall.Sync()
			if err := exec.Command(cmd).Run(); err != nil {
				log.Printf("%s: %v", cmd, err)
			}
			u.holdSince = time.Time{}
			time.Sleep(5 * time.Second)
			continue
		case held >= holdShow:
			img = lcdRenderPowerOff(float64(held-holdShow)/float64(holdOff-holdShow), title, scr.w, scr.h)
		case u.overlay:
			img, shownPage = renderCall(call, now, scr.w, scr.h), -1
		case u.smsOn:
			img, shownPage = renderSMS(toast, now.In(zone), scr.w, scr.h), -1
		default:
			page := cfg.pages[u.idx]
			if page != shownPage || now.Sub(dataAt) >= time.Second {
				data, dataAt, shownPage = collect(page), now, page
			}
			data.Now = now.In(zone)
			img = lcdRender(data, page, scr.w, scr.h)
		}
		if !lit {
			scr.last = nil
		}
		if err := scr.show(img); err != nil {
			log.Fatalf("framebuffer: %v", err) // procd starts us again
		}
		if !lit { // light up only after the new picture is there
			light(true)
			lit = true
		}
	}
}
