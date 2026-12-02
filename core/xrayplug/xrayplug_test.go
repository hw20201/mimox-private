package xrayplug

import "testing"

func TestValidateRejectsIncompleteOutbounds(t *testing.T) {
	valid := []byte(`{
		"inbounds": [{"tag":"in-1","listen":"127.0.0.1","port":20001,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u","pass":"p"}]}}],
		"outbounds": [{"tag":"out-1","protocol":"vless","settings":{"vnext":[{"address":"a.example.com","port":443,"users":[{"id":"b831381d-6324-4d53-ad4f-8cda48b30811"}]}]}}]
	}`)
	if err := Validate(valid); err != nil {
		t.Fatalf("expected valid config to pass, got %v", err)
	}

	cases := []struct {
		name string
		cfg  string
	}{
		{
			"missing protocol",
			`{"inbounds":[{"tag":"in-1","listen":"127.0.0.1","port":20001,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u","pass":"p"}]}}],"outbounds":[{"tag":"o","settings":{}}]}`,
		},
		{
			"vless missing users",
			`{"inbounds":[{"tag":"in-1","listen":"127.0.0.1","port":20001,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u","pass":"p"}]}}],"outbounds":[{"tag":"o","protocol":"vless","settings":{"vnext":[{"address":"a.example.com","port":443,"users":[]}]}}]}`,
		},
		{
			"trojan missing password",
			`{"inbounds":[{"tag":"in-1","listen":"127.0.0.1","port":20001,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u","pass":"p"}]}}],"outbounds":[{"tag":"o","protocol":"trojan","settings":{"servers":[{"address":"a.example.com","port":443}]}}]}`,
		},
		{
			"reality missing publicKey",
			`{"inbounds":[{"tag":"in-1","listen":"127.0.0.1","port":20001,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u","pass":"p"}]}}],"outbounds":[{"tag":"o","protocol":"vless","settings":{"vnext":[{"address":"a.example.com","port":443,"users":[{"id":"b831381d-6324-4d53-ad4f-8cda48b30811"}]}]},"streamSettings":{"security":"reality","realitySettings":{}}}]}`,
		},
		{
			"wireguard missing secretKey",
			`{"inbounds":[{"tag":"in-1","listen":"127.0.0.1","port":20001,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u","pass":"p"}]}}],"outbounds":[{"tag":"o","protocol":"wireguard","settings":{"address":["10.0.0.2/32"],"peers":[{"publicKey":"abc","endpoint":"1.1.1.1:51820"}]}}]}`,
		},
	}
	for _, tc := range cases {
		if err := Validate([]byte(tc.cfg)); err == nil {
			t.Fatalf("%s: expected Validate error, got nil", tc.name)
		}
	}
}
