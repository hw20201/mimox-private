package engine

import (
	"slices"
	"testing"
)

func TestParseSystemDnsCSV(t *testing.T) {
	cases := []struct {
		name string
		raw  string
		want []string
	}{
		{
			name: "empty",
			raw:  "   ",
			want: nil,
		},
		{
			name: "ipv4 and ipv6 without port",
			raw:  "192.168.1.1, 2001:4860:4860::8888",
			want: []string{"192.168.1.1:53", "[2001:4860:4860::8888]:53"},
		},
		{
			name: "preserves explicit port and ipv6 zone",
			raw:  "10.0.0.1:5353,[fe80::1%wlan0]:53,fe80::2%eth0",
			want: []string{"10.0.0.1:5353", "[fe80::1%wlan0]:53", "[fe80::2%eth0]:53"},
		},
		{
			name: "filters loopback tun dns invalid and duplicates",
			raw:  "127.0.0.1,::1,0.0.0.0,172.19.0.2,not-an-ip,192.168.31.1,192.168.31.1:53,::ffff:192.168.31.1",
			want: []string{"192.168.31.1:53"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := ParseSystemDnsCSV(tc.raw)
			if !slices.Equal(got, tc.want) {
				t.Fatalf("ParseSystemDnsCSV(%q) = %v, want %v", tc.raw, got, tc.want)
			}
		})
	}
}
