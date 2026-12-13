// Package webhook verifies Toast webhook deliveries:
// Base64(HMAC-SHA256(secret, body)) in Toast-Signature, ±5 minute timestamp drift, 2 MB cap.
package webhook

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	MaxPayloadBytes = 2 << 20 // 2 MiB = 2,097,152 bytes
	MaxClockDrift   = 5 * time.Minute
)

var (
	ErrTooLarge     = errors.New("payload exceeds 2MB limit")
	ErrBadTimestamp = errors.New("missing or invalid Toast-Timestamp")
	ErrReplayWindow = errors.New("timestamp outside ±5 minute window")
	ErrNoSignature  = errors.New("missing Toast-Signature")
	ErrBadSignature = errors.New("signature mismatch")
)

// Sign returns the Base64-encoded HMAC-SHA256 of body.
func Sign(secret string, body []byte) string {
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write(body)
	return base64.StdEncoding.EncodeToString(mac.Sum(nil))
}

// ParseTimestamp accepts epoch seconds, epoch milliseconds or RFC 3339.
func ParseTimestamp(raw string) (time.Time, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return time.Time{}, ErrBadTimestamp
	}
	if n, err := strconv.ParseInt(raw, 10, 64); err == nil {
		if n < 1_000_000_000_000 {
			return time.Unix(n, 0).UTC(), nil
		}
		return time.UnixMilli(n).UTC(), nil
	}
	t, err := time.Parse(time.RFC3339Nano, raw)
	if err != nil {
		return time.Time{}, ErrBadTimestamp
	}
	return t.UTC(), nil
}

// Verify checks size, freshness and signature (constant-time compare).
func Verify(secret string, body []byte, signature, timestamp string, now time.Time) (time.Time, error) {
	if len(body) > MaxPayloadBytes {
		return time.Time{}, ErrTooLarge
	}
	ts, err := ParseTimestamp(timestamp)
	if err != nil {
		return time.Time{}, err
	}
	drift := now.Sub(ts)
	if drift < 0 {
		drift = -drift
	}
	if drift > MaxClockDrift {
		return time.Time{}, ErrReplayWindow
	}
	if strings.TrimSpace(signature) == "" {
		return time.Time{}, ErrNoSignature
	}
	if !hmac.Equal([]byte(Sign(secret, body)), []byte(strings.TrimSpace(signature))) {
		return time.Time{}, ErrBadSignature
	}
	return ts, nil
}
