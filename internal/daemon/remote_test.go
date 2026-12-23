package daemon

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ryoku-dev/ryotunes/internal/bus"
	"github.com/ryoku-dev/ryotunes/internal/model"
	"github.com/ryoku-dev/ryotunes/internal/protocol"
	"github.com/ryoku-dev/ryotunes/internal/store"
)

func newRemoteTestApp(t *testing.T) (*App, *store.Store) {
	t.Helper()
	root := t.TempDir()
	st, err := store.Open(store.Dirs{
		Data: filepath.Join(root, "data"), Cache: filepath.Join(root, "cache"),
		Config: filepath.Join(root, "config"), State: filepath.Join(root, "state"), Runtime: filepath.Join(root, "run"),
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = st.Close() })
	app := &App{
		Store: st,
		Bus:   &bus.Fanout{},
		Log:   slog.New(slog.NewTextHandler(io.Discard, nil)),
		ctx:   context.Background(),
	}
	app.Remote = NewRemoteServer(app)
	app.Remote.addr = "127.0.0.1:0"
	app.Remote.disableMDNS = true
	app.Server = &Server{app: app, conns: make(map[*serverConn]struct{})}
	t.Cleanup(func() { _ = app.Remote.Close() })
	return app, st
}

type remoteWireMessage struct {
	ID     *uint64         `json:"id"`
	Result json.RawMessage `json:"result"`
	Error  *protocol.Error `json:"error"`
	Event  string          `json:"event"`
	Data   json.RawMessage `json:"data"`
}

type remoteTestClient struct {
	t      *testing.T
	conn   net.Conn
	enc    *protocol.Encoder
	reader *bufio.Reader
	nextID uint64
}

func dialRemote(t *testing.T, addr string) *remoteTestClient {
	t.Helper()
	conn, err := net.DialTimeout("tcp", addr, 2*time.Second)
	if err != nil {
		t.Fatalf("dial remote %s: %v", addr, err)
	}
	client := &remoteTestClient{
		t: t, conn: conn, enc: protocol.NewEncoder(conn),
		reader: bufio.NewReaderSize(conn, 4096),
	}
	t.Cleanup(func() { _ = conn.Close() })
	return client
}

func (c *remoteTestClient) writeRaw(text string) {
	c.t.Helper()
	if _, err := c.conn.Write([]byte(text)); err != nil {
		c.t.Fatalf("write raw: %v", err)
	}
}

func (c *remoteTestClient) send(method string, params any) uint64 {
	c.t.Helper()
	c.nextID++
	raw, err := json.Marshal(params)
	if err != nil {
		c.t.Fatal(err)
	}
	request := protocol.Request{ID: c.nextID, Method: method, Params: raw}
	if err := c.conn.SetWriteDeadline(time.Now().Add(2 * time.Second)); err != nil {
		c.t.Fatal(err)
	}
	if err := c.enc.Encode(request); err != nil {
		c.t.Fatalf("send %s: %v", method, err)
	}
	_ = c.conn.SetWriteDeadline(time.Time{})
	return c.nextID
}

func (c *remoteTestClient) readLine() (remoteWireMessage, error) {
	c.t.Helper()
	if err := c.conn.SetReadDeadline(time.Now().Add(3 * time.Second)); err != nil {
		return remoteWireMessage{}, err
	}
	line, err := protocol.ReadLine(c.reader)
	if err != nil {
		return remoteWireMessage{}, err
	}
	_ = c.conn.SetReadDeadline(time.Time{})
	var msg remoteWireMessage
	if err := json.Unmarshal(line, &msg); err != nil {
		return remoteWireMessage{}, err
	}
	return msg, nil
}

func (c *remoteTestClient) rpc(method string, params any) remoteWireMessage {
	c.t.Helper()
	id := c.send(method, params)
	for {
		msg, err := c.readLine()
		if err != nil {
			c.t.Fatalf("read response to %s (id %d): %v", method, id, err)
		}
		if msg.ID == nil {
			continue
		}
		if *msg.ID != id {
			c.t.Fatalf("response id = %d, want %d", *msg.ID, id)
		}
		return msg
	}
}

func (c *remoteTestClient) expectClosed() {
	c.t.Helper()
	if err := c.conn.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
		c.t.Fatal(err)
	}
	_, err := protocol.ReadLine(c.reader)
	if err == nil {
		c.t.Fatal("expected connection to be closed, but read a line")
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		c.t.Fatal("timed out waiting for connection close")
	}
}

func decodeResult[T any](t *testing.T, msg remoteWireMessage) T {
	t.Helper()
	if msg.Error != nil {
		t.Fatalf("unexpected error: %+v", msg.Error)
	}
	var out T
	if err := json.Unmarshal(msg.Result, &out); err != nil {
		t.Fatalf("decode result %s: %v", string(msg.Result), err)
	}
	return out
}

func TestRemoteSettingsDefaultsAndValidation(t *testing.T) {
	defaults := model.DefaultSettings()
	if defaults.RemoteControl {
		t.Fatal("remote_control should default to false")
	}
	if defaults.RemotePort != 8765 {
		t.Fatalf("remote_port default = %d, want 8765", defaults.RemotePort)
	}
	for _, value := range []string{"true", "false"} {
		if err := model.ValidateSetting("remote_control", value); err != nil {
			t.Fatalf("remote_control %q: %v", value, err)
		}
	}
	if err := model.ValidateSetting("remote_control", "yes"); err == nil {
		t.Fatal("remote_control accepted non-boolean")
	}
	for _, value := range []string{"1024", "8765", "65535"} {
		if err := model.ValidateSetting("remote_port", value); err != nil {
			t.Fatalf("remote_port %q: %v", value, err)
		}
	}
	for _, value := range []string{"1023", "65536", "abc", ""} {
		err := model.ValidateSetting("remote_port", value)
		if err == nil || err.Error() != "Remote port must be between 1024 and 65535." {
			t.Fatalf("remote_port %q error = %v", value, err)
		}
	}
	if err := model.ValidateSetting("remote_code", "ABCDEFGH"); err == nil {
		t.Fatal("daemon-only remote_code should not validate as a renderer setting")
	}
	if err := model.ValidateSetting("remote_token", strings.Repeat("a", 64)); err == nil {
		t.Fatal("daemon-only remote_token should not validate as a renderer setting")
	}
}

func TestRemoteSettingsAreRendererVisibleButSecretsAreNot(t *testing.T) {
	app, st := newRemoteTestApp(t)
	if err := st.SetSetting("remote_control", "true"); err != nil {
		t.Fatal(err)
	}
	if err := st.SetSetting("remote_port", "9000"); err != nil {
		t.Fatal(err)
	}
	if err := st.KV().Set("remote_code", "ABCDEFGH"); err != nil {
		t.Fatal(err)
	}
	if err := st.KV().Set("remote_token", strings.Repeat("ab", 32)); err != nil {
		t.Fatal(err)
	}
	settings := st.Settings()
	if !settings.RemoteControl || settings.RemotePort != 9000 {
		t.Fatalf("typed settings = %+v", settings)
	}
	snapshot := st.SettingsSnapshot()
	if snapshot["remote_control"] != "true" || snapshot["remote_port"] != "9000" {
		t.Fatalf("snapshot missing remote settings: %+v", snapshot)
	}
	if _, ok := snapshot["remote_code"]; ok {
		t.Fatal("snapshot leaked remote_code")
	}
	if _, ok := snapshot["remote_token"]; ok {
		t.Fatal("snapshot leaked remote_token")
	}
	if err := st.SetSetting("remote_code", "ABCDEFGH"); err == nil {
		t.Fatal("renderer SetSetting accepted remote_code")
	}
	status := call[protocol.RemoteStatus](t, app, protocol.MethodRemoteStatus, protocol.Null{})
	if status.Protocol != protocol.Version || status.Name == "" {
		t.Fatalf("status = %+v", status)
	}
	if status.Code != "" {
		t.Fatalf("disabled status exposed code %q", status.Code)
	}
}

func TestRemoteCodeAndTokenGeneration(t *testing.T) {
	seen := make(map[string]bool)
	for i := 0; i < 64; i++ {
		code, err := generatePairingCode()
		if err != nil {
			t.Fatal(err)
		}
		if len(code) != 8 || !validPairingCode(code) {
			t.Fatalf("generated code %q is invalid", code)
		}
		for _, ch := range code {
			if strings.ContainsRune("IO01", ch) {
				t.Fatalf("code %q contains ambiguous character %q", code, ch)
			}
		}
		seen[code] = true
	}
	if len(seen) < 60 {
		t.Fatalf("pairing codes repeat too often: %d unique of 64", len(seen))
	}
	token, err := generateRemoteToken()
	if err != nil {
		t.Fatal(err)
	}
	if len(token) != 64 || !validRemoteToken(token) {
		t.Fatalf("generated token %q is invalid", token)
	}
	if strings.ToLower(token) != token {
		t.Fatalf("token %q is not lowercase", token)
	}
	for _, bad := range []string{"ABCDEFGI", "ABCDEFG0", "ABCDEFG", "abcdefgh"} {
		if validPairingCode(bad) {
			t.Fatalf("validPairingCode accepted %q", bad)
		}
	}
	for _, bad := range []string{strings.Repeat("A", 64), strings.Repeat("a", 63), strings.Repeat("g", 64)} {
		if validRemoteToken(bad) {
			t.Fatalf("validRemoteToken accepted %q", bad)
		}
	}
	if got := normalizePairingCode(" abcd-efgh "); got != "ABCDEFGH" {
		t.Fatalf("normalizePairingCode = %q, want ABCDEFGH", got)
	}
	if got := normalizePairingCode("ab cd\tef-gh"); got != "ABCDEFGH" {
		t.Fatalf("normalizePairingCode = %q, want ABCDEFGH", got)
	}
}

func TestRemoteStartGeneratesAndPersistsPairingSecrets(t *testing.T) {
	app, st := newRemoteTestApp(t)
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	code, _ := st.Setting("remote_code")
	token, _ := st.Setting("remote_token")
	if !validPairingCode(code) || !validRemoteToken(token) {
		t.Fatalf("start did not generate pairing secrets: code=%q token=%q", code, token)
	}
	if err := app.Remote.Stop(); err != nil {
		t.Fatal(err)
	}
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	againCode, _ := st.Setting("remote_code")
	againToken, _ := st.Setting("remote_token")
	if againCode != code || againToken != token {
		t.Fatalf("pairing secrets changed across restart: %q/%q vs %q/%q", code, token, againCode, againToken)
	}
	status := app.Remote.Status(false)
	if status.Code != code || !status.Enabled || status.Port != 8765 {
		t.Fatalf("status = %+v", status)
	}
	if err := app.Remote.ResetPairing(); err != nil {
		t.Fatal(err)
	}
	newCode, _ := st.Setting("remote_code")
	newToken, _ := st.Setting("remote_token")
	if newCode == code || newToken == token {
		t.Fatal("reset did not rotate code and token")
	}
	if !validPairingCode(newCode) || !validRemoteToken(newToken) {
		t.Fatalf("rotated secrets invalid: code=%q token=%q", newCode, newToken)
	}
}

func TestRemotePairAuthAndStatusRedaction(t *testing.T) {
	app, st := newRemoteTestApp(t)
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	code, _ := st.Setting("remote_code")
	token, _ := st.Setting("remote_token")
	client := dialRemote(t, app.Remote.Addr())

	hello := client.rpc(protocol.MethodHello, protocol.Null{})
	helloResult := decodeResult[protocol.Hello](t, hello)
	if helloResult.Protocol != protocol.Version {
		t.Fatalf("pre-auth hello = %+v", helloResult)
	}

	badPair := client.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: "ZZZZ-ZZZZ", DeviceName: "Phone"})
	if badPair.Error == nil || badPair.Error.Code != protocol.ErrorUnauthorized ||
		badPair.Error.Message != "That pairing code isn't right." {
		t.Fatalf("bad pair = %+v", badPair.Error)
	}

	formatted := strings.ToLower(code[:4]) + "-" + strings.ToLower(code[4:])
	pair := client.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: formatted, DeviceName: "Phone"})
	pairResult := decodeResult[protocol.RemotePairResult](t, pair)
	if pairResult.Token != token || pairResult.Protocol != protocol.Version || pairResult.Name != hostname() {
		t.Fatalf("pair result = %+v", pairResult)
	}

	statusMsg := client.rpc(protocol.MethodRemoteStatus, protocol.Null{})
	status := decodeResult[protocol.RemoteStatus](t, statusMsg)
	if !status.Enabled || status.Port != 8765 || status.Protocol != protocol.Version {
		t.Fatalf("remote status = %+v", status)
	}
	if status.Code != "" {
		t.Fatalf("remote connection saw pairing code %q", status.Code)
	}
	if status.Clients != 1 {
		t.Fatalf("remote status clients = %d, want 1", status.Clients)
	}

	second := dialRemote(t, app.Remote.Addr())
	badAuth := second.rpc(protocol.MethodRemoteAuth, protocol.RemoteAuthParams{Token: strings.Repeat("0", 64)})
	if badAuth.Error == nil || badAuth.Error.Code != protocol.ErrorUnauthorized ||
		badAuth.Error.Message != "This phone isn't paired with this computer." {
		t.Fatalf("bad auth = %+v", badAuth.Error)
	}
	goodAuth := second.rpc(protocol.MethodRemoteAuth, protocol.RemoteAuthParams{Token: strings.ToUpper(token)})
	authResult := decodeResult[protocol.RemoteHello](t, goodAuth)
	if !authResult.OK || authResult.Protocol != protocol.Version || authResult.Name != hostname() {
		t.Fatalf("auth result = %+v", authResult)
	}

	local := call[protocol.RemoteStatus](t, app, protocol.MethodRemoteStatus, protocol.Null{})
	if local.Code != code {
		t.Fatalf("local status code = %q, want %q", local.Code, code)
	}
	if local.Clients != 2 {
		t.Fatalf("local status clients = %d, want 2", local.Clients)
	}
}

func TestRemotePreAuthRejectsAndCloses(t *testing.T) {
	app, _ := newRemoteTestApp(t)
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	for _, method := range []string{protocol.MethodGetProvider, protocol.MethodSubscribe, protocol.MethodRemoteStatus, "nope"} {
		client := dialRemote(t, app.Remote.Addr())
		response := client.rpc(method, protocol.Null{})
		if response.Error == nil || response.Error.Code != protocol.ErrorUnauthorized {
			t.Fatalf("pre-auth %s = %+v", method, response.Error)
		}
		client.expectClosed()
	}
}

func TestRemoteAllowlistDeniesUnlistedMethods(t *testing.T) {
	app, st := newRemoteTestApp(t)
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	code, _ := st.Setting("remote_code")
	client := dialRemote(t, app.Remote.Addr())
	decodeResult[protocol.RemotePairResult](t, client.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: code}))

	denied := client.rpc(protocol.MethodSetSetting, protocol.SetSettingParams{Key: "volume", Value: "5"})
	if denied.Error == nil || denied.Error.Code != protocol.ErrorFailed ||
		denied.Error.Message != "That action isn't available from the phone." {
		t.Fatalf("set_setting = %+v", denied.Error)
	}
	if value, _ := st.Setting("volume"); value == "5" {
		t.Fatal("denied method still changed the setting")
	}
	for _, method := range []string{
		protocol.MethodQuit, protocol.MethodGetSettings, protocol.MethodRemoteSetEnabled,
		protocol.MethodRemoteResetPairing, protocol.MethodRemotePair, protocol.MethodRemoteAuth,
		protocol.MethodOpenExternal, protocol.MethodSetEqualizer,
	} {
		response := client.rpc(method, protocol.Null{})
		if response.Error == nil || response.Error.Code != protocol.ErrorFailed {
			t.Fatalf("%s was not denied: %+v", method, response.Error)
		}
	}
	allowed := client.rpc(protocol.MethodGetProvider, protocol.Null{})
	if allowed.Error != nil {
		t.Fatalf("allowed get_provider failed: %+v", allowed.Error)
	}
	provider := decodeResult[protocol.ProviderResult](t, allowed)
	if provider.Provider != model.ProviderYouTube {
		t.Fatalf("provider = %q", provider.Provider)
	}
}

func TestRemoteAttemptLockoutPerConnectionAndIP(t *testing.T) {
	app, _ := newRemoteTestApp(t)
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	client := dialRemote(t, app.Remote.Addr())
	for attempt := 1; attempt <= 5; attempt++ {
		response := client.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: "AAAA-AAAA"})
		if response.Error == nil || response.Error.Code != protocol.ErrorUnauthorized {
			t.Fatalf("attempt %d = %+v", attempt, response.Error)
		}
	}
	client.expectClosed()

	locked := dialRemote(t, app.Remote.Addr())
	response := locked.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: "AAAA-AAAA"})
	if response.Error == nil || response.Error.Code != protocol.ErrorUnauthorized {
		t.Fatalf("locked attempt = %+v", response.Error)
	}
	locked.expectClosed()
}

func TestRemoteSubscribeSnapshotAndEvents(t *testing.T) {
	app, st := newRemoteTestApp(t)
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	code, _ := st.Setting("remote_code")
	token, _ := st.Setting("remote_token")
	if err := st.SetSetting("remote_control", "true"); err != nil {
		t.Fatal(err)
	}
	client := dialRemote(t, app.Remote.Addr())
	decodeResult[protocol.RemotePairResult](t, client.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: code}))

	subscribe := client.rpc(protocol.MethodSubscribe, protocol.SubscribeParams{})
	if subscribe.Error != nil {
		t.Fatalf("subscribe: %+v", subscribe.Error)
	}
	if strings.Contains(string(subscribe.Result), token) || strings.Contains(string(subscribe.Result), code) {
		t.Fatalf("snapshot leaked pairing secrets: %s", string(subscribe.Result))
	}
	snapshot := decodeResult[protocol.Snapshot](t, subscribe)
	if snapshot.Settings["remote_control"] != "true" {
		t.Fatalf("snapshot settings missing remote_control: %+v", snapshot.Settings)
	}
	if _, ok := snapshot.Settings["remote_code"]; ok {
		t.Fatal("snapshot settings leaked remote_code")
	}
	if _, ok := snapshot.Settings["remote_token"]; ok {
		t.Fatal("snapshot settings leaked remote_token")
	}
	if got := app.Server.Clients(); got != 1 {
		t.Fatalf("Server.Clients() = %d, want 1", got)
	}

	app.Bus.Emit(protocol.EventVolume, 37)
	for {
		msg, err := client.readLine()
		if err != nil {
			t.Fatalf("read event: %v", err)
		}
		if msg.Event == "" {
			continue
		}
		if msg.Event != protocol.EventVolume || string(msg.Data) != "37" {
			t.Fatalf("event = %q data = %s", msg.Event, string(msg.Data))
		}
		break
	}

	_ = client.conn.Close()
	deadline := time.Now().Add(2 * time.Second)
	for app.Server.Clients() != 0 {
		if time.Now().After(deadline) {
			t.Fatalf("Server.Clients() = %d after remote close, want 0", app.Server.Clients())
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestRemoteEnableDisableResetDisconnects(t *testing.T) {
	app, st := newRemoteTestApp(t)
	initial := call[protocol.RemoteStatus](t, app, protocol.MethodRemoteStatus, protocol.Null{})
	if initial.Enabled || initial.Code != "" {
		t.Fatalf("initial status = %+v", initial)
	}

	enabled := call[protocol.RemoteStatus](t, app, protocol.MethodRemoteSetEnabled, protocol.RemoteSetEnabledParams{Enabled: true})
	if !enabled.Enabled || !validPairingCode(enabled.Code) || enabled.Protocol != protocol.Version {
		t.Fatalf("enabled status = %+v", enabled)
	}
	if value, _ := st.Setting("remote_control"); value != "true" {
		t.Fatalf("remote_control setting = %q, want true", value)
	}
	addr := app.Remote.Addr()
	if addr == "" {
		t.Fatal("listener did not start")
	}
	client := dialRemote(t, addr)
	decodeResult[protocol.RemotePairResult](t, client.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: enabled.Code}))
	oldToken := client.rpc(protocol.MethodRemoteStatus, protocol.Null{})
	decodeResult[protocol.RemoteStatus](t, oldToken)

	reset := call[protocol.RemoteStatus](t, app, protocol.MethodRemoteResetPairing, protocol.Null{})
	if !reset.Enabled || reset.Code == enabled.Code || !validPairingCode(reset.Code) {
		t.Fatalf("reset status = %+v", reset)
	}
	if reset.Clients != 0 {
		t.Fatalf("reset left %d clients connected", reset.Clients)
	}
	client.expectClosed()

	fresh := dialRemote(t, addr)
	oldCode := fresh.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: enabled.Code})
	if oldCode.Error == nil || oldCode.Error.Code != protocol.ErrorUnauthorized {
		t.Fatalf("old code still paired: %+v", oldCode.Error)
	}
	_ = fresh.conn.Close()

	fresh2 := dialRemote(t, addr)
	decodeResult[protocol.RemotePairResult](t, fresh2.rpc(protocol.MethodRemotePair, protocol.RemotePairParams{Code: reset.Code}))

	disabled := call[protocol.RemoteStatus](t, app, protocol.MethodRemoteSetEnabled, protocol.RemoteSetEnabledParams{Enabled: false})
	if disabled.Enabled || disabled.Code != "" || disabled.Clients != 0 {
		t.Fatalf("disabled status = %+v", disabled)
	}
	if value, _ := st.Setting("remote_control"); value != "false" {
		t.Fatalf("remote_control setting = %q, want false", value)
	}
	fresh2.expectClosed()
	if _, err := net.DialTimeout("tcp", addr, 300*time.Millisecond); err == nil {
		t.Fatal("listener still accepting after disable")
	}
	if err := app.Remote.Stop(); err != nil {
		t.Fatalf("idempotent stop: %v", err)
	}
	reenabled := call[protocol.RemoteStatus](t, app, protocol.MethodRemoteSetEnabled, protocol.RemoteSetEnabledParams{Enabled: true})
	if !reenabled.Enabled || !validPairingCode(reenabled.Code) {
		t.Fatalf("re-enabled status = %+v", reenabled)
	}
	if err := app.Remote.Start(); err != nil {
		t.Fatalf("idempotent start: %v", err)
	}
}

func TestRemoteNDJSONFramingAndMalformedRequests(t *testing.T) {
	app, _ := newRemoteTestApp(t)
	if err := app.Remote.Start(); err != nil {
		t.Fatal(err)
	}
	client := dialRemote(t, app.Remote.Addr())

	// Malformed JSON gets bad_request without dropping the connection.
	client.writeRaw("{\"id\":1\n")
	msg, err := client.readLine()
	if err != nil {
		t.Fatal(err)
	}
	if msg.Error == nil || msg.Error.Code != protocol.ErrorBadRequest {
		t.Fatalf("malformed request response = %+v", msg)
	}

	// A fragmented line is reassembled until the newline.
	client.writeRaw("{\"id\":2,\"method\":\"hello\",")
	time.Sleep(20 * time.Millisecond)
	client.writeRaw("\"params\":null}\n")
	for {
		msg, err = client.readLine()
		if err != nil {
			t.Fatal(err)
		}
		if msg.ID != nil && *msg.ID == 2 {
			decodeResult[protocol.Hello](t, msg)
			break
		}
	}

	// Two pipelined requests produce two responses in order.
	client.writeRaw("{\"id\":3,\"method\":\"hello\",\"params\":null}\n{\"id\":4,\"method\":\"hello\",\"params\":null}\n")
	seen := map[uint64]bool{}
	for len(seen) < 2 {
		msg, err := client.readLine()
		if err != nil {
			t.Fatal(err)
		}
		if msg.ID != nil {
			seen[*msg.ID] = true
		}
	}
	if !seen[3] || !seen[4] {
		t.Fatalf("pipelined responses = %v", seen)
	}
}
