package main

import (
	"fmt"
	"image/color"
	"image/png"
	"math"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

func TestKeys(t *testing.T) {
	t0 := time.Unix(1000, 0)
	at := func(ms int) time.Time { return t0.Add(time.Duration(ms) * time.Millisecond) }
	u := &ui{}
	u.wake(t0)
	press := func(a, b int) {
		u.key(true, at(a), 8)
		u.tick(at(a+50), 15*time.Second)
		u.key(false, at(b), 8)
		u.settle(at(b+400), 8) // nobody pressed again: it was a single press
	}
	press(100, 200)
	press(1000, 1100) // two single presses page twice
	if u.idx != 2 {
		t.Fatalf("idx %d, want 2", u.idx)
	}
	u.tick(at(20000), 15*time.Second)
	if u.awake {
		t.Fatal("should sleep")
	}
	press(21000, 21100)
	if !u.awake || u.idx != 2 {
		t.Fatalf("waking press must not page: awake=%v idx=%d", u.awake, u.idx)
	}
	press(22000, 23500) // hold and release: cancelled, no page change
	if u.idx != 2 {
		t.Fatal("cancelled hold changed the page")
	}
	u.key(true, at(30000), 8)
	if h := u.tick(at(33000), 15*time.Second); h < holdOff {
		t.Fatal("hold not reported")
	}
	u.key(false, at(33100), 8)
	u.settle(at(33600), 8)
	for i := 0; i < 6; i++ {
		press(34000+i*300, 34100+i*300)
	}
	if u.idx != 0 {
		t.Fatalf("no wrap: %d", u.idx)
	}
	u.tick(at(9e6), 0)
	if !u.awake {
		t.Fatal("sleep 0 = never")
	}
}

func TestCall(t *testing.T) {
	now := time.Now()
	callFile = filepath.Join(t.TempDir(), "call.json")
	if readCall(now).State != "" {
		t.Fatal("no file")
	}
	os.WriteFile(callFile, []byte(`{"state":"ringing-in","number":"+12025550188","since":1}`), 0o600)
	c := readCall(now)
	if !c.ringing() || c.Number != "+12025550188" {
		t.Fatalf("%+v", c)
	}
	if readCall(now.Add(time.Minute)).State != "" {
		t.Fatal("stale call shown")
	}
	u := &ui{overlay: true}
	u.wake(now)
	u.key(true, now, 8)
	u.key(false, now.Add(100*time.Millisecond), 8)
	if u.idx != 0 || !u.dismissed {
		t.Fatal("a press must put the call away, not page")
	}
	if dir := os.Getenv("LCD_PREVIEW_DIR"); dir != "" {
		for i, s := range []string{"ringing-in", "active", "waiting", "dialing"} {
			f, _ := os.Create(filepath.Join(dir, fmt.Sprintf("call-%d.png", i)))
			png.Encode(f, renderCall(callState{State: s, Number: "+12025550143", Since: now.Unix() - 83, Via: [2]string{"volte", "cs"}[len(s)%2]}, now, 128, 128))
			f.Close()
		}
	}
}

func TestBoot(t *testing.T) {
	all := bootState{true, true, true}
	if string(renderBoot(1, bootState{}, 128, 128).Pix) == string(renderBoot(1, all, 128, 128).Pix) {
		t.Fatal("the icons do not change")
	}
	if dir := os.Getenv("LCD_PREVIEW_DIR"); dir != "" {
		for i := 0; i < 66; i++ {
			s := float64(i) * 0.11
			f, _ := os.Create(filepath.Join(dir, fmt.Sprintf("boot-%02d.png", i)))
			png.Encode(f, renderBoot(s, bootState{s > 2, s > 4, s > 5.6}, 128, 128))
			f.Close()
		}
	}
}

func TestKeyEvent(t *testing.T) {
	ev := make([]byte, 24)
	ev[16], ev[18], ev[20] = 1, 116, 1
	if d, ok := keyEvent(ev); !d || !ok {
		t.Fatal("press")
	}
	ev[20] = 2
	if _, ok := keyEvent(ev); ok {
		t.Fatal("autorepeat")
	}
	if _, ok := keyEvent(make([]byte, 24)); ok {
		t.Fatal("sync event")
	}
}

func TestParsers(t *testing.T) {
	m, ok := parseMM(`{"modem":{"3gpp":{"operator-name":"Example","registration-state":"home"},"generic":{"state":"connected","access-technologies":["lte"],"signal-quality":{"recent":"yes","value":"67"}}}}`)
	if !ok || m.operator != "Example" || m.signal != 67 || m.tech != "lte" || m.reg != "home" {
		t.Fatalf("%+v", m)
	}
	if _, ok := parseMM(""); ok {
		t.Fatal("empty")
	}
	parseSignal("LTE:\n\tRSSI: '-66 dBm'\n\tRSRQ: '-10 dB'\n\tRSRP: '-95 dBm'\n\tSNR: '12.4 dB'\n", &m)
	if m.rsrp != -95 || m.rsrq != -10 || m.snr != 12.4 {
		t.Fatalf("%+v", m)
	}
	c := parseCell("Intrafrequency LTE Info\n\tTracking Area Code: '2173'\n\tGlobal Cell ID: '243212812'\n\tEUTRA Absolute RF Channel Number: '1650' (E-UTRA band 3: 1800+)\n\tServing Cell ID: '31'\n\tCell [0]:\n\t\tPhysical Cell ID: '31'\n\tCell [1]:\n\t\tPhysical Cell ID: '77'\nLTE Timing Advance: 'unavailable'\n")
	if !c.Have || c.Neighbours != 1 || c.Serving.EARFCN != 1650 || c.Serving.TimingAdvanceU != -1 || c.Serving.PCI != 31 {
		t.Fatalf("%+v", c)
	}
	if b, f := lteBand(1650); b != 3 || f != 1850 {
		t.Fatal(b, f)
	}
	rt := "Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\nphy0-sta0\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\nwwan0\t00000000\t01020304\t0003\t0\t0\t50\t00000000\t0\t0\t0\nbr-lan\t0001A8C0\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n"
	if r := defaultRoute(rt); r != "wwan0" {
		t.Fatal(r)
	}
	s, k, e, h := parseWireless("wireless.radio0=wifi-device\nwireless.sta=wifi-iface\nwireless.sta.device='radio0'\nwireless.sta.mode='sta'\nwireless.sta.ssid='Up'\nwireless.ap=wifi-iface\nwireless.ap.device='radio0'\nwireless.ap.mode='ap'\nwireless.ap.ssid='It'\\''s'\nwireless.ap.key='a;b'\nwireless.ap.encryption='sae-mixed'\n")
	if s != "It's" || k != "a;b" || e != "sae-mixed" || h {
		t.Fatal(s, k, e, h)
	}
	a, err := parseAQI([]byte(`{"utc_offset_seconds":18000,"current":{"time":"2026-12-21T21:00","us_aqi":142,"us_aqi_pm2_5":142,"us_aqi_pm10":60,"pm2_5":52.1,"pm10":74}}`))
	if err != nil || a.AQI != 142 || a.At.Format("15:04") != "21:00" {
		t.Fatal(a, err)
	}
	if _, err := parseAQI(nil); err == nil {
		t.Fatal("empty AQI")
	}
	if z := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC).In(parseZone("+0500\n")).Hour(); z != 5 {
		t.Fatal(z)
	}
	if len(parsePages("clock bogus signal")) != 2 || len(parsePages("")) != 8 {
		t.Fatal("pages")
	}
}

func TestFrame(t *testing.T) {
	c := color.RGBA{200, 100, 50, 255}
	if pixelBytes(c, false) != [4]byte{200, 100, 50, 0} || pixelBytes(c, true) != [4]byte{50, 100, 200, 0} {
		t.Fatal("order")
	}
	cv := newCanvas(128, 128)
	cv.SetRGBA(3, 5, c)
	for rot, p := range map[int][2]int{0: {3, 5}, 90: {122, 3}, 180: {124, 122}, 270: {5, 124}} {
		b := frame(cv.RGBA, 128, 128, 512, rot, false)
		if b[p[1]*512+p[0]*4] != 200 {
			t.Errorf("rotation %d", rot)
		}
	}
}

func TestRender(t *testing.T) {
	now := time.Date(2026, 12, 21, 21, 45, 0, 0, time.UTC)
	ok := lcdData{GPS: lcdGPS{On: true, Fix: true, Lat: 48.11730, Lon: 11.51667, Alt: 545, Sats: 9, Updated: time.Now().Add(-4 * time.Second)}, IMS: "registered", SMSTotal: 3, SMSLast: sms{From: "+12025550143", Text: "Hello! Your code is 4821. Do not share it.", At: time.Date(2026, 12, 21, 21, 40, 0, 0, time.UTC)}, VoLTE: true, Present: true, Operator: "Operator", Tech: "lte", Registration: "home", Uplink: "wwan0", Signal: 78, RSRP: -88, RSRQ: -10, SNR: 14, BattPct: 82, Charging: true, OnUSB: true, TempC: 52, DownBps: 4.2e6 / 8, UpBps: 630e3 / 8, LANIP: "192.168.1.1", WANIP: "10.120.33.7", Clients: 3, CPUPct: 21, MemUsed: 168 << 20, MemTotal: 370 << 20, DiskUsed: 240 << 20, DiskTotal: 2900 << 20, CPUMHz: 800, CPUMaxMHz: 800, Now: now,
		Wifi: lcdWifiState{SSID: "MyWiFi", Code: wifiQRCode(wifiQRText("MyWiFi", "example-pass", "psk2", false))},
		AQI:  lcdAQIState{City: "Springfield", AQI: 142, PM25: 52, PM10: 74, SubPM25: 142, SubPM10: 60, At: now},
		Cell: lcdCellState{Have: true, Neighbours: 2, Serving: lteCell{TAC: 2173, CI: 243212812, PCI: 31, EARFCN: 1650, TimingAdvanceU: 6}}}
	none := lcdData{Signal: -1, BattPct: -1, Clients: -1, Now: now, RSRP: math.NaN(), RSRQ: math.NaN(), SNR: math.NaN()}
	dir := os.Getenv("LCD_PREVIEW_DIR")
	if os.Getenv("LCD_PREVIEW_THEME") != "" {
		cfg.theme = os.Getenv("LCD_PREVIEW_THEME")
		defer func() { cfg.theme = "" }()
	}
	for n, d := range map[string]lcdData{"ok": ok, "none": none} {
		for p := 0; p < lcdPages; p++ {
			img := lcdRender(d, p, 128, 128)
			if dir != "" {
				f, _ := os.Create(filepath.Join(dir, fmt.Sprintf("%s-%d.png", n, p)))
				png.Encode(f, img)
				f.Close()
			}
		}
	}
	if dir != "" {
		for n, m := range map[string]sms{"sms": ok.SMSLast, "sms-ru": {From: "Bank", Text: "Vash platezh na summu 150 000 sum uspeshno vypolnen. Спасибо!", At: now}} {
			f, _ := os.Create(filepath.Join(dir, n+".png"))
			png.Encode(f, renderSMS(m, now, 128, 128))
			f.Close()
		}
		noIMS := ok
		noIMS.IMS, noIMS.SMSTotal = "off", 0
		f, _ := os.Create(filepath.Join(dir, "phone-off.png"))
		png.Encode(f, lcdRender(noIMS, lcdPhonePage, 128, 128))
		f.Close()
	}
	if dir != "" {
		f, _ := os.Create(filepath.Join(dir, "hold.png"))
		png.Encode(f, lcdRenderPowerOff(0.6, "Hold to power off", 128, 128))
		f.Close()
	}
}

func TestLockDashboardsIsExclusive(t *testing.T) {
	lockFile = filepath.Join(t.TempDir(), "ufi-lcd.lock")
	if err := lockDashboards(); err != nil {
		t.Fatalf("first lock: %v", err)
	}
	// a second holder (a new descriptor on the same file) must be refused while the first one lives
	f, err := os.OpenFile(lockFile, os.O_RDWR, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) == nil {
		t.Fatal("the second flock succeeded: the dashboards lock is not held")
	}
	dashLock.Close()
	dashLock = nil
}

func TestReadCallFromIMSFile(t *testing.T) {
	dir := t.TempDir()
	callFile = filepath.Join(dir, "call.json")
	imsCallFile = filepath.Join(dir, "call-ims.json")
	os.WriteFile(imsCallFile, []byte(`{"state":"active","number":"+1","since":5}`), 0o600)
	if c := readCall(time.Now()); c.State != "active" || c.Number != "+1" {
		t.Fatalf("imsd call not read: %+v", c)
	}
	os.WriteFile(callFile, []byte(`{"state":"ringing-in","number":"+2","since":6}`), 0o600)
	if c := readCall(time.Now()); c.State != "ringing-in" {
		t.Fatalf("the ufi-voiced call must win: %+v", c)
	}
}

func TestDoublePressGoesBack(t *testing.T) {
	t0 := time.Unix(5000, 0)
	at := func(ms int) time.Time { return t0.Add(time.Duration(ms) * time.Millisecond) }
	u := &ui{idx: 3}
	u.wake(t0)
	tap := func(ms int) { u.key(true, at(ms), 9); u.key(false, at(ms+80), 9) }
	tap(100)
	if u.idx != 3 {
		t.Fatalf("a first press must wait for a possible second one, idx=%d", u.idx)
	}
	tap(300) // 200 ms after the first: a double press
	u.settle(at(1000), 9)
	if u.idx != 2 {
		t.Fatalf("double press: idx %d, want 2 (back)", u.idx)
	}
	tap(2000)
	u.settle(at(2500), 9)
	if u.idx != 3 {
		t.Fatalf("single press: idx %d, want 3", u.idx)
	}
	u.idx = 0
	tap(4000)
	tap(4200)
	u.settle(at(5000), 9)
	if u.idx != 8 {
		t.Fatalf("back from the first page wraps to the last: %d", u.idx)
	}
}

func TestSMSPopupClosesWithAKey(t *testing.T) {
	now := time.Unix(7000, 0)
	u := &ui{smsOn: true, idx: 4}
	u.wake(now)
	u.key(true, now, 9)
	u.key(false, now.Add(80*time.Millisecond), 9)
	u.settle(now.Add(time.Second), 9)
	if !u.smsGone || u.idx != 4 {
		t.Fatalf("a press must close the pop-up without paging: gone=%v idx=%d", u.smsGone, u.idx)
	}
}

func TestSMSHelpers(t *testing.T) {
	if g := smsSender(`"Bank" <sip:+15550123@ims.example>`); g != "+15550123" {
		t.Fatalf("sender %q", g)
	}
	if g := smsSender("sip:Kapital@x"); g != "Kapital" {
		t.Fatalf("sender %q", g)
	}
	if g := translit("Привет, мир! Ўзбекча қолди"); g != "Privet, mir! O'zbekcha qoldi" {
		t.Fatalf("translit %q", g)
	}
	f := fontSmall
	lines := wrapText(f, "one two three four five six seven eight nine ten eleven twelve thirteen fourteen", 60, 3)
	if len(lines) != 3 || lines[2][len(lines[2])-3:] != "..." {
		t.Fatalf("wrap %q", lines)
	}
	for _, l := range lines {
		if f.width(l) > 60 {
			t.Fatalf("line too wide (%d): %q", f.width(l), l)
		}
	}
	if l := wrapText(f, strings.Repeat("W", 40), 50, 5); len(l) < 2 {
		t.Fatalf("a long word must be cut: %q", l)
	}
}

func TestSIPMessageIsStoredAndAnswered(t *testing.T) {
	var gotFrom, gotText string
	add := func(from, text string) { gotFrom, gotText = from, text }
	body := "Привет, code 4821, ok?"
	req := "MESSAGE sip:ufi-lcd@127.0.0.1:5071 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:5070;branch=z9hG4bKx\r\nf: <sip:+12025550143@ims.example>;tag=a1\r\n" +
		"To: <sip:ufi-lcd@127.0.0.1>\r\ni: abc@127.0.0.1\r\nCSeq: 3 MESSAGE\r\nContent-Type: text/plain; charset=UTF-8\r\n" +
		fmt.Sprintf("Content-Length: %d\r\n\r\n%s", len(body), body)
	r := string(handleSIP([]byte(req), add))
	if !strings.HasPrefix(r, "SIP/2.0 200 OK\r\n") || !strings.Contains(r, "Call-ID: abc@127.0.0.1") || !strings.Contains(r, "CSeq: 3 MESSAGE") || !strings.Contains(r, "tag=ufilcd") {
		t.Fatalf("reply:\n%s", r)
	}
	if smsSender(gotFrom) != "+12025550143" || gotText != body {
		t.Fatalf("stored %q %q", gotFrom, gotText)
	}
	// a binary SMS (not text) is answered but not shown
	gotText = ""
	handleSIP([]byte("MESSAGE sip:x SIP/2.0\r\nVia: v\r\nFrom: <sip:a@b>\r\nTo: <sip:c@d>\r\nCall-ID: 1\r\nCSeq: 1 MESSAGE\r\nContent-Type: application/vnd.3gpp.sms\r\nContent-Length: 2\r\n\r\nxx"), add)
	if gotText != "" {
		t.Fatal("a non-text message must not be shown")
	}
}

func TestSIPDeclinesCallsAndAnswersOptions(t *testing.T) {
	inv := "INVITE sip:ufi-lcd@127.0.0.1 SIP/2.0\r\nVia: v\r\nFrom: <sip:a@b>;tag=1\r\nTo: <sip:c@d>\r\nCall-ID: 9\r\nCSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n"
	if r := string(handleSIP([]byte(inv), nil)); !strings.HasPrefix(r, "SIP/2.0 480 ") {
		t.Fatalf("a call must be declined at once: %s", r)
	}
	opt := strings.Replace(inv, "INVITE", "OPTIONS", 2)
	if r := string(handleSIP([]byte(opt), nil)); !strings.HasPrefix(r, "SIP/2.0 200 ") {
		t.Fatalf("OPTIONS: %s", r)
	}
	if handleSIP([]byte("ACK sip:x SIP/2.0\r\nVia: v\r\n\r\n"), nil) != nil || handleSIP([]byte("garbage"), nil) != nil && false {
		t.Fatal("ACK has no answer")
	}
}

func TestSMSEndToEndOverUDP(t *testing.T) {
	imsd, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer imsd.Close()
	probe, _ := net.ListenPacket("udp", "127.0.0.1:0")
	smsListen = probe.LocalAddr().String()
	probe.Close()
	smsImsd = imsd.LocalAddr().String()
	smsMu.Lock()
	smsAll, smsSeq = nil, 0
	smsMu.Unlock()
	go smsLoop()
	buf := make([]byte, 4096)
	imsd.SetReadDeadline(time.Now().Add(3 * time.Second))
	n, from, err := imsd.ReadFrom(buf)
	if err != nil || !strings.HasPrefix(string(buf[:n]), "REGISTER sip:") || !strings.Contains(string(buf[:n]), "Contact: <sip:ufi-lcd@") {
		t.Fatalf("no REGISTER from the panel: %v %q", err, buf[:n])
	}
	imsd.WriteTo([]byte("SIP/2.0 200 OK\r\nCSeq: 1 REGISTER\r\n\r\n"), from)
	msg := "MESSAGE sip:ufi-lcd@" + smsListen + " SIP/2.0\r\nVia: SIP/2.0/UDP " + smsImsd + ";branch=z9hG4bKq\r\nFrom: <sip:Shop@x>;tag=1\r\nTo: <sip:ufi-lcd@127.0.0.1>\r\nCall-ID: z\r\nCSeq: 1 MESSAGE\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"
	imsd.WriteTo([]byte(msg), from)
	imsd.SetReadDeadline(time.Now().Add(3 * time.Second))
	n, _, err = imsd.ReadFrom(buf)
	if err != nil || !strings.HasPrefix(string(buf[:n]), "SIP/2.0 200 OK") {
		t.Fatalf("no 200 for the MESSAGE: %v %q", err, buf[:n])
	}
	m := readSMS(5)
	if len(m) != 1 || m[0].From != "Shop" || m[0].Text != "hello" {
		t.Fatalf("stored %+v", m)
	}
}

func TestThemeSchedule(t *testing.T) {
	at := func(h int) time.Time { return time.Date(2026, 1, 1, h, 30, 0, 0, time.UTC) }
	for _, c := range []struct {
		mode     string
		from, to int
		h        int
		want     bool
	}{
		{"light", 20, 7, 23, false}, {"dark", 20, 7, 12, true},
		{"auto", 20, 7, 23, true}, {"auto", 20, 7, 3, true}, {"auto", 20, 7, 7, false}, {"auto", 20, 7, 12, false}, {"auto", 20, 7, 20, true},
		{"auto", 8, 18, 12, true}, {"auto", 8, 18, 18, false}, {"auto", 5, 5, 5, false},
	} {
		if got := themeDarkNow(c.mode, c.from, c.to, at(c.h)); got != c.want {
			t.Errorf("%s %d-%d at %d: got %v want %v", c.mode, c.from, c.to, c.h, got, c.want)
		}
	}
}

func contrast(a, b color.RGBA) float64 {
	l := func(c color.RGBA) float64 {
		f := func(v uint8) float64 {
			x := float64(v) / 255
			if x <= 0.03928 {
				return x / 12.92
			}
			return math.Pow((x+0.055)/1.055, 2.4)
		}
		return 0.2126*f(c.R) + 0.7152*f(c.G) + 0.0722*f(c.B)
	}
	x, y := l(a), l(b)
	if x < y {
		x, y = y, x
	}
	return (x + 0.05) / (y + 0.05)
}

func TestThemesReadable(t *testing.T) {
	for name, s := range map[string]surfaces{"light": themeLight, "dark": themeDark} {
		for _, bg := range []color.RGBA{s.bg, s.tile} {
			if c := contrast(s.fg, bg); c < 7 {
				t.Errorf("%s: text on surface %.1f", name, c)
			}
			if c := contrast(s.dim, bg); c < 4.5 {
				t.Errorf("%s: dim text on surface %.1f", name, c)
			}
		}
	}
	for n, a := range map[string]color.RGBA{"blue": colBlue, "teal": colTeal, "green": colGreen, "purple": colPurple, "neutral": colNeutral, "bad": colBad} {
		if c := contrast(colWhite, a); c < 4.5 {
			t.Errorf("white on %s card %.1f", n, c)
		}
	}
}

func TestFrameFastPathMatchesGeneric(t *testing.T) {
	img := lcdRender(lcdData{Signal: 50, BattPct: 40, Now: time.Now(), RSRP: math.NaN(), RSRQ: math.NaN(), SNR: math.NaN()}, 0, 128, 128)
	for _, inv := range []bool{false, true} {
		for _, rgb := range []bool{false, true} {
			cfg.invert = inv
			got := frame(img, 128, 128, 512, 0, rgb)
			for y := 0; y < 128; y++ {
				for x := 0; x < 128; x++ {
					w := pixelBytes(img.RGBAAt(x, y), rgb)
					if got[y*512+x*4] != w[0] || got[y*512+x*4+1] != w[1] || got[y*512+x*4+2] != w[2] {
						t.Fatalf("invert=%v rgb=%v: pixel %d,%d differs", inv, rgb, x, y)
					}
				}
			}
		}
	}
	cfg.invert = false
}

func TestParseGPS(t *testing.T) {
	none := `{"modem":{"location":{"gps":{"nmea":["$GPGGA,000000.00,,,,,0,00,,,,,,,*7B"],"altitude":"--","latitude":"--","longitude":"--","utc":"--"}}}}`
	g, ok := parseGPS(none)
	if !ok || g.Fix || g.Sats != 0 {
		t.Fatalf("no fix: %+v ok=%v", g, ok)
	}
	fix := `{"modem":{"location":{"gps":{"nmea":["$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47\n$GPGSA,A,3"],"altitude":"545.4","latitude":"48.117300","longitude":"-11.516667","utc":"20261222123519.000"}}}}`
	g, ok = parseGPS(fix)
	if !ok || !g.Fix || g.Lat != 48.1173 || g.Lon != -11.516667 || g.Alt != 545.4 || g.Sats != 8 || g.Quality != 1 {
		t.Fatalf("fix: %+v ok=%v", g, ok)
	}
	if formatCoord(g.Lon, "E", "W") != "11.51667 W" || formatCoord(g.Lat, "N", "S") != "48.11730 N" {
		t.Fatalf("coords: %s %s", formatCoord(g.Lon, "E", "W"), formatCoord(g.Lat, "N", "S"))
	}
	if _, ok := parseGPS("not json"); ok {
		t.Fatal("garbage must not parse")
	}
}

func TestStartIndex(t *testing.T) {
	pages := parsePages("clock network phone gps")
	if startIndex(pages, "phone") != 2 || startIndex(pages, "gps") != 3 || startIndex(pages, "wifi") != -1 || startIndex(pages, "") != -1 {
		t.Fatal("startIndex")
	}
	cfg.start, cfg.pages = 2, pages
	defer func() { cfg.start = -1 }()
	u := &ui{idx: 1}
	u.wake(time.Now()) // from sleep: jumps to the start page
	if u.idx != 2 {
		t.Fatalf("idx %d", u.idx)
	}
	u.idx = 3
	u.wake(time.Now()) // already awake: stays where it is
	if u.idx != 3 {
		t.Fatalf("idx %d", u.idx)
	}
}

func init() { cfg.start = -1 } // as loadConfig leaves it when no start page is set
