package procmatch

import "testing"

func TestWildcard(t *testing.T) {
	for _, c := range []struct {
		pat, s string
		want   bool
	}{
		{"游戏?.exe", "游戏1.exe", true}, // '?' is one character, not one byte
		{"?戏.exe", "游戏.exe", true},
		{"游戏?.exe", "游戏12.exe", false},
		{"*启动器*", `d:\games\某某启动器\launcher.exe`, true},
		{`d:\games\*`, `d:\games\a\b.exe`, true},
		{`d:\games\*`, `d:\other\b.exe`, false},
		{"a*b*c*d*e*f*g*h*i*j*x", "abcdefghijabcdefghijabcdefghij", false}, // no blow-up
		{"", "", true},
		{"*", "", true},
	} {
		if got := Wildcard(c.pat, c.s); got != c.want {
			t.Errorf("Wildcard(%q, %q) = %v", c.pat, c.s, got)
		}
	}
}
