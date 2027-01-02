package main

import (
	"testing"
	"time"
)

func benchData() lcdData {
	return lcdData{VoLTE: true, Present: true, Operator: "Operator", Tech: "lte", Registration: "home", Uplink: "wwan0", Signal: 78, RSRP: -88, RSRQ: -10, SNR: 14, BattPct: 82, Charging: true, OnUSB: true, TempC: 52, LANIP: "192.168.1.1", WANIP: "10.120.33.7", Clients: 3, CPUPct: 21, MemUsed: 168 << 20, MemTotal: 370 << 20, DiskUsed: 240 << 20, DiskTotal: 2900 << 20, CPUMHz: 800, CPUMaxMHz: 800, Now: time.Now()}
}

func BenchmarkRenderClock(b *testing.B) {
	d := benchData()
	for i := 0; i < b.N; i++ {
		lcdRender(d, 0, 128, 128)
	}
}

func BenchmarkRenderNetwork(b *testing.B) {
	d := benchData()
	for i := 0; i < b.N; i++ {
		lcdRender(d, 1, 128, 128)
	}
}

func BenchmarkFrame(b *testing.B) {
	img := lcdRender(benchData(), 0, 128, 128)
	for i := 0; i < b.N; i++ {
		frame(img, 128, 128, 512, 0, true)
	}
}
