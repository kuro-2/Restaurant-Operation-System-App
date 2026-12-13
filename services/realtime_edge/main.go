// realtime_edge: optional self-hosted Toast webhook ingress.
// On Supabase, the same job is done by the `toast-webhook` Edge Function and live updates
// go through Supabase Realtime. Use this binary only if you run the platform outside Supabase.
//
//	TOAST_WEBHOOK_SECRET=... SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... go run .
package main

import (
	"bytes"
	"encoding/json"
	"io"
	"log"
	"net/http"
	"os"
	"time"

	"github.com/kuro-2/qsr-platform/services/realtime_edge/webhook"
)

func main() {
	secret := os.Getenv("TOAST_WEBHOOK_SECRET")
	base := os.Getenv("SUPABASE_URL")
	key := os.Getenv("SUPABASE_SERVICE_ROLE_KEY")
	brandID := os.Getenv("BRAND_ID")
	if secret == "" || base == "" || key == "" || brandID == "" {
		log.Fatal("TOAST_WEBHOOK_SECRET, SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY and BRAND_ID are required")
	}

	http.HandleFunc("/webhooks/toast", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "POST only", http.StatusMethodNotAllowed)
			return
		}
		body, err := io.ReadAll(io.LimitReader(r.Body, webhook.MaxPayloadBytes+1))
		if err != nil {
			http.Error(w, "read error", http.StatusBadRequest)
			return
		}
		ts, err := webhook.Verify(secret, body, r.Header.Get("Toast-Signature"), r.Header.Get("Toast-Timestamp"), time.Now())
		switch err {
		case nil:
		case webhook.ErrTooLarge:
			http.Error(w, err.Error(), http.StatusRequestEntityTooLarge)
			return
		case webhook.ErrBadTimestamp:
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		default:
			http.Error(w, err.Error(), http.StatusUnauthorized)
			return
		}
		var event map[string]any
		if json.Unmarshal(body, &event) != nil {
			http.Error(w, "body is not JSON", http.StatusBadRequest)
			return
		}
		payload, _ := json.Marshal(map[string]any{
			"p_brand_id": brandID, "p_event": event, "p_bytes": len(body),
			"p_signature_valid": true, "p_toast_ts": ts.Format(time.RFC3339),
		})
		req, _ := http.NewRequest(http.MethodPost, base+"/rest/v1/rpc/ingest_toast_webhook", bytes.NewReader(payload))
		req.Header.Set("apikey", key)
		req.Header.Set("Authorization", "Bearer "+key)
		req.Header.Set("Content-Type", "application/json")
		res, err := http.DefaultClient.Do(req)
		if err != nil || res.StatusCode >= 300 {
			log.Printf("ingest failed: %v", err)
			http.Error(w, "ingest failed", http.StatusBadGateway)
			return
		}
		defer res.Body.Close()
		w.Header().Set("Content-Type", "application/json")
		io.Copy(w, res.Body)
	})

	addr := ":8088"
	log.Printf("realtime_edge listening on %s", addr)
	log.Fatal(http.ListenAndServe(addr, nil))
}
