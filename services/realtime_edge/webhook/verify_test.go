package webhook

import (
	"errors"
	"strconv"
	"testing"
	"time"
)

func TestKnownVector(t *testing.T) {
	got := Sign("key", []byte("The quick brown fox jumps over the lazy dog"))
	if got != "97yD9DBThCSxMpjmqm+xQ+9NWaFJRhdZl0edvC0aPNg=" {
		t.Fatalf("unexpected signature %s", got)
	}
}

func TestVerify(t *testing.T) {
	now := time.Date(2026, 12, 13, 12, 0, 0, 0, time.UTC)
	body := []byte(`{"eventCategory":"orders","guid":"evt-1"}`)
	secret := "whsec_test_only"
	good := Sign(secret, body)
	ms := func(d time.Duration) string { return strconv.FormatInt(now.Add(d).UnixMilli(), 10) }

	cases := []struct {
		name string
		body []byte
		sig  string
		ts   string
		want error
	}{
		{"valid", body, good, ms(-time.Minute), nil},
		{"valid iso", body, good, now.Format(time.RFC3339), nil},
		{"tampered", []byte(`{"guid":"evt-2"}`), good, ms(0), ErrBadSignature},
		{"replay", body, good, ms(-5*time.Minute - time.Second), ErrReplayWindow},
		{"future", body, good, ms(6 * time.Minute), ErrReplayWindow},
		{"no sig", body, "", ms(0), ErrNoSignature},
		{"no ts", body, good, "", ErrBadTimestamp},
		{"too large", make([]byte, MaxPayloadBytes+1), good, ms(0), ErrTooLarge},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, err := Verify(secret, c.body, c.sig, c.ts, now)
			if !errors.Is(err, c.want) {
				t.Fatalf("want %v, got %v", c.want, err)
			}
		})
	}
}

func TestParseTimestampSeconds(t *testing.T) {
	ts, err := ParseTimestamp("1765627200")
	if err != nil || ts.Year() != 2025 {
		t.Fatalf("seconds parse failed: %v %v", ts, err)
	}
}
