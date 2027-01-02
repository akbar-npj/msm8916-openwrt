package main

// Messages straight from imsd. imsd presents the line to the LAN as a tiny SIP provider and hands every SMS
// to each registered device as a SIP MESSAGE. The panel registers as one more such device ("ufi-lcd",
// 127.0.0.1:5071) and answers MESSAGE with 200. It keeps no account and opens nothing but a loopback UDP socket.
// Calls are forked to every device too: this one declines them at once (480) so it never delays the phones.

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"log"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"
)

var (
	smsListen = "127.0.0.1:5071" // our own address, also the Contact we register
	smsImsd   = "127.0.0.1:5070" // imsd's LAN side
)

const (
	smsRegExpires = 600
	smsRegEvery   = 240 * time.Second
	smsRegRetry   = 20 * time.Second
	smsMaxBody    = 2048
)

type sipMsg struct {
	start string
	hdr   map[string][]string // lower-case names, compact forms expanded
	body  []byte
}

var sipCompact = map[string]string{"v": "via", "f": "from", "t": "to", "i": "call-id", "m": "contact", "c": "content-type", "l": "content-length"}

func parseSIP(pkt []byte) (sipMsg, bool) {
	head, body, _ := bytes.Cut(pkt, []byte("\r\n\r\n"))
	lines := strings.Split(string(head), "\r\n")
	if len(lines) == 0 || lines[0] == "" {
		return sipMsg{}, false
	}
	m := sipMsg{start: lines[0], hdr: map[string][]string{}}
	for _, l := range lines[1:] {
		k, v, ok := strings.Cut(l, ":")
		if !ok {
			continue
		}
		k = strings.ToLower(strings.TrimSpace(k))
		if full, ok := sipCompact[k]; ok {
			k = full
		}
		m.hdr[k] = append(m.hdr[k], strings.TrimSpace(v))
	}
	if n, err := strconv.Atoi(m.first("content-length")); err == nil && n >= 0 && n < len(body) {
		body = body[:n]
	}
	if len(body) > smsMaxBody {
		body = body[:smsMaxBody]
	}
	m.body = body
	return m, true
}

func (m sipMsg) first(k string) string {
	if v := m.hdr[k]; len(v) > 0 {
		return v[0]
	}
	return ""
}

func (m sipMsg) method() string {
	f := strings.Fields(m.start)
	if len(f) == 0 || strings.HasPrefix(m.start, "SIP/2.0") {
		return ""
	}
	return f[0]
}

// reply builds a response without a body from the request.
func (m sipMsg) reply(code int, reason string) []byte {
	var b bytes.Buffer
	fmt.Fprintf(&b, "SIP/2.0 %d %s\r\n", code, reason)
	for _, v := range m.hdr["via"] {
		fmt.Fprintf(&b, "Via: %s\r\n", v)
	}
	fmt.Fprintf(&b, "From: %s\r\n", m.first("from"))
	to := m.first("to")
	if !strings.Contains(to, "tag=") && code != 100 {
		to += ";tag=ufilcd"
	}
	fmt.Fprintf(&b, "To: %s\r\nCall-ID: %s\r\nCSeq: %s\r\nUser-Agent: ufi-lcd\r\nContent-Length: 0\r\n\r\n", to, m.first("call-id"), m.first("cseq"))
	return b.Bytes()
}

// handleSIP answers one request from imsd; a stored message goes through add.
func handleSIP(pkt []byte, add func(from, text string)) []byte {
	m, ok := parseSIP(pkt)
	if !ok {
		return nil
	}
	switch m.method() {
	case "MESSAGE":
		ct := strings.ToLower(m.first("content-type"))
		if strings.HasPrefix(ct, "text/plain") || ct == "" {
			add(m.first("from"), strings.ToValidUTF8(string(m.body), "?"))
		}
		return m.reply(200, "OK")
	case "OPTIONS":
		return m.reply(200, "OK")
	case "INVITE":
		return m.reply(480, "Temporarily Unavailable")
	case "CANCEL", "BYE":
		return m.reply(200, "OK")
	case "ACK", "":
		return nil
	}
	return m.reply(405, "Method Not Allowed")
}

func randHex(n int) string {
	b := make([]byte, n)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func registerRequest(cseq int, callID string) []byte {
	host, port, _ := net.SplitHostPort(smsListen)
	return []byte(fmt.Sprintf("REGISTER sip:%s SIP/2.0\r\nVia: SIP/2.0/UDP %s:%s;branch=z9hG4bK%s;rport\r\nMax-Forwards: 70\r\n"+
		"From: <sip:ufi-lcd@%s>;tag=%s\r\nTo: <sip:ufi-lcd@%s>\r\nCall-ID: %s\r\nCSeq: %d REGISTER\r\n"+
		"Contact: <sip:ufi-lcd@%s:%s>\r\nExpires: %d\r\nUser-Agent: ufi-lcd\r\nContent-Length: 0\r\n\r\n",
		smsImsd, host, port, randHex(6), host, randHex(4), host, callID, cseq, host, port, smsRegExpires))
}

// smsLoop registers on imsd and receives messages until the process ends. It is quiet when imsd is not there.
func smsLoop() {
	pc, err := net.ListenPacket("udp", smsListen)
	if err != nil {
		log.Printf("sms: %v (messages are not shown on the panel)", err)
		return
	}
	dst, err := net.ResolveUDPAddr("udp", smsImsd)
	if err != nil {
		return
	}
	regOK := make(chan struct{}, 1)
	go func() {
		callID, cseq, ok := randHex(8)+"@ufi-lcd", 0, false
		for {
			cseq++
			pc.WriteTo(registerRequest(cseq, callID), dst)
			wait := smsRegRetry
			select {
			case <-regOK:
				if !ok {
					log.Printf("sms: registered on imsd")
				}
				ok, wait = true, smsRegEvery
			case <-time.After(3 * time.Second):
				if ok {
					log.Printf("sms: imsd does not answer")
				}
				ok = false
			}
			time.Sleep(wait)
		}
	}()
	buf := make([]byte, 4096)
	for {
		n, from, err := pc.ReadFrom(buf)
		if err != nil {
			return
		}
		pkt := append([]byte(nil), buf[:n]...)
		if bytes.HasPrefix(pkt, []byte("SIP/2.0 200")) && bytes.Contains(pkt, []byte("REGISTER")) {
			select {
			case regOK <- struct{}{}:
			default:
			}
			continue
		}
		if r := handleSIP(pkt, smsAdd); r != nil {
			pc.WriteTo(r, from)
		}
	}
}

// ---- the messages kept in memory (RAM only: they can hold one-time codes)

var (
	smsMu  sync.Mutex
	smsAll []sms // newest first
	smsSeq int
)

func smsAdd(from, text string) {
	smsMu.Lock()
	defer smsMu.Unlock()
	smsSeq++
	if len(text) > smsMaxText {
		text = text[:smsMaxText]
	}
	m := sms{ID: strconv.Itoa(smsSeq), From: smsSender(from), Text: strings.ToValidUTF8(text, "?"), At: time.Now()}
	smsAll = append([]sms{m}, smsAll...)
	log.Printf("sms: message %s from %s, %d bytes", m.ID, m.From, len(m.Text)) // never the text
	if len(smsAll) > smsKeep {
		smsAll = smsAll[:smsKeep]
	}
}

// readSMS returns the newest messages first.
func readSMS(n int) []sms {
	smsMu.Lock()
	defer smsMu.Unlock()
	cutoff := time.Now().Add(-smsMaxAge)
	var out []sms
	for _, m := range smsAll {
		if m.At.After(cutoff) && len(out) < n {
			out = append(out, m)
		}
	}
	return out
}
