package main

// Messages received through imsd (see sipsms.go): the sender, the text and what the 128x128 ASCII-only panel needs to show them.

import (
	"strings"
	"time"
)

const (
	smsKeep    = 30                 // messages kept in memory
	smsMaxAge  = 7 * 24 * time.Hour // and for how long
	smsMaxText = 480                // bytes of text kept
)

type sms struct {
	ID, From, Text string
	At             time.Time
}

// smsSender turns a SIP From ("Name" <sip:+1202...@host>) into what is worth showing: the number, or the name.
func smsSender(from string) string {
	from = strings.TrimSpace(from)
	for _, scheme := range []string{"sip:", "sips:", "tel:"} {
		if i := strings.Index(from, scheme); i >= 0 {
			rest := from[i+len(scheme):]
			if j := strings.IndexAny(rest, "@;>"); j >= 0 {
				rest = rest[:j]
			}
			if rest != "" {
				return rest
			}
		}
	}
	return strings.Trim(from, "\"<> ")
}

// The panel font is ASCII only: Cyrillic is shown transliterated (what people write in Latin anyway), the rest as ?.
var translitTable = strings.NewReplacer(
	"а", "a", "б", "b", "в", "v", "г", "g", "д", "d", "е", "e", "ё", "yo", "ж", "zh", "з", "z", "и", "i", "й", "y",
	"к", "k", "л", "l", "м", "m", "н", "n", "о", "o", "п", "p", "р", "r", "с", "s", "т", "t", "у", "u", "ф", "f",
	"х", "kh", "ц", "ts", "ч", "ch", "ш", "sh", "щ", "sch", "ъ", "", "ы", "y", "ь", "", "э", "e", "ю", "yu", "я", "ya",
	"ў", "o'", "қ", "q", "ғ", "g'", "ҳ", "h",
	"А", "A", "Б", "B", "В", "V", "Г", "G", "Д", "D", "Е", "E", "Ё", "Yo", "Ж", "Zh", "З", "Z", "И", "I", "Й", "Y",
	"К", "K", "Л", "L", "М", "M", "Н", "N", "О", "O", "П", "P", "Р", "R", "С", "S", "Т", "T", "У", "U", "Ф", "F",
	"Х", "Kh", "Ц", "Ts", "Ч", "Ch", "Ш", "Sh", "Щ", "Sch", "Ъ", "", "Ы", "Y", "Ь", "", "Э", "E", "Ю", "Yu", "Я", "Ya",
	"Ў", "O'", "Қ", "Q", "Ғ", "G'", "Ҳ", "H",
	"“", "\"", "”", "\"", "‘", "'", "’", "'", "–", "-", "—", "-", "…", "...", " ", " ", "\r", "", "\n", " ", "\t", " ",
)

func translit(s string) string { return translitTable.Replace(s) }

// wrapText breaks s into lines that fit w pixels in font f, at most max lines (the last one ends in "..." when cut).
func wrapText(f *smoothFont, s string, w, max int) []string {
	var lines []string
	line := ""
	flush := func() {
		if line != "" {
			lines = append(lines, line)
			line = ""
		}
	}
	for _, word := range strings.Fields(translit(s)) {
		for f.width(word) > w { // a word wider than the line: cut it
			cut := len(word) - 1
			for cut > 1 && f.width(word[:cut]) > w {
				cut--
			}
			flush()
			lines = append(lines, word[:cut])
			word = word[cut:]
		}
		try := word
		if line != "" {
			try = line + " " + word
		}
		if f.width(try) > w {
			flush()
			line = word
		} else {
			line = try
		}
	}
	flush()
	if len(lines) > max {
		lines = lines[:max]
		last := lines[max-1]
		for len(last) > 0 && f.width(last+"...") > w {
			last = last[:len(last)-1]
		}
		lines[max-1] = last + "..."
	}
	return lines
}
