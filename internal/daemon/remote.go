package daemon

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/ryoku-dev/ryotunes/internal/model"
	"github.com/ryoku-dev/ryotunes/internal/protocol"
)

const (
	// remotePairingAlphabet is the unambiguous uppercase pairing alphabet.
	remotePairingAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	remotePairingCodeLen  = 8
	remoteTokenBytes      = 32
	remoteDefaultPort     = 8765
	remoteMaxAttempts     = 5
	remoteAttemptWindow   = time.Minute
)

type remoteContextKey struct{}

// withRemoteOrigin marks a dispatch context as coming from a LAN remote connection.
func withRemoteOrigin(ctx context.Context) context.Context {
	if ctx == nil {
		ctx = context.Background()
	}
	return context.WithValue(ctx, remoteContextKey{}, true)
}

func isRemoteOrigin(ctx context.Context) bool {
	if ctx == nil {
		return false
	}
	remote, _ := ctx.Value(remoteContextKey{}).(bool)
	return remote
}

// remoteAllowed is the post-authentication method allowlist for phone remotes.
var remoteAllowed = map[string]bool{
	protocol.MethodSubscribe:            true,
	protocol.MethodHello:                true,
	protocol.MethodGetPlayback:          true,
	protocol.MethodGetQueue:             true,
	protocol.MethodGetProvider:          true,
	protocol.MethodGetHome:              true,
	protocol.MethodGetHomeMore:          true,
	protocol.MethodGetLibrary:           true,
	protocol.MethodGetPlaylist:          true,
	protocol.MethodGetPlaylistMore:      true,
	protocol.MethodGetAlbum:             true,
	protocol.MethodGetArtist:            true,
	protocol.MethodGetLyrics:            true,
	protocol.MethodGetEqualizer:         true,
	protocol.MethodListEqualizerPresets: true,
	protocol.MethodListeningStats:       true,
	protocol.MethodListeningDays:        true,
	protocol.MethodWeekRecap:            true,
	protocol.MethodSearch:               true,
	protocol.MethodSearchPage:           true,
	protocol.MethodSearchPageMore:       true,
	protocol.MethodSearchAll:            true,
	protocol.MethodSearchAllMore:        true,
	protocol.MethodSearchCards:          true,
	protocol.MethodSearchCardsPage:      true,
	protocol.MethodSearchCardsMore:      true,
	protocol.MethodPlay:                 true,
	protocol.MethodPlayAt:               true,
	protocol.MethodPlayPlaylist:         true,
	protocol.MethodPlayIndex:            true,
	protocol.MethodPlaylistIndex:        true,
	protocol.MethodNextTrack:            true,
	protocol.MethodPrevTrack:            true,
	protocol.MethodTogglePause:          true,
	protocol.MethodSeek:                 true,
	protocol.MethodSetVolume:            true,
	protocol.MethodToggleShuffle:        true,
	protocol.MethodSetRepeat:            true,
	protocol.MethodSetStopAfterCurrent:  true,
	protocol.MethodAddToQueue:           true,
	protocol.MethodPlayNext:             true,
	protocol.MethodMoveInQueue:          true,
	protocol.MethodRemoveFromQueue:      true,
	protocol.MethodClearQueued:          true,
	protocol.MethodStartRadio:           true,
	protocol.MethodPlayRadioStation:     true,
	protocol.MethodRadioStations:        true,
	protocol.MethodRate:                 true,
	protocol.MethodCreatePlaylist:       true,
	protocol.MethodAddToPlaylist:        true,
	protocol.MethodRemoveFromPlaylist:   true,
	protocol.MethodDeletePlaylist:       true,
	protocol.MethodEditPlaylistDetails:  true,
	protocol.MethodSetAlbumSaved:        true,
	protocol.MethodSetArtistSubscribed:  true,
	protocol.MethodSetProvider:          true,
	protocol.MethodGetAccount:           true,
	protocol.MethodGetAccountIdentities: true,
	protocol.MethodRemoteStatus:         true,
}

// RemoteServer owns the LAN phone remote TCP listener and its connections.
type RemoteServer struct {
	app *App
	log *slog.Logger

	// addr overrides the listen address in tests; empty means 0.0.0.0:<port>.
	addr        string
	disableMDNS bool

	mu       sync.Mutex
	listener net.Listener
	conns    map[*remoteConn]struct{}
	running  bool
	closed   bool
	mdns     *MDNSResponder

	pairMu sync.Mutex

	rateMu     sync.Mutex
	ipFailures map[string][]time.Time
}

// NewRemoteServer builds a stopped phone remote server bound to app.
func NewRemoteServer(app *App) *RemoteServer {
	return &RemoteServer{
		app:        app,
		log:        appLogger(app),
		conns:      make(map[*remoteConn]struct{}),
		ipFailures: make(map[string][]time.Time),
	}
}

func appLogger(app *App) *slog.Logger {
	if app != nil && app.Log != nil {
		return app.Log
	}
	return slog.Default()
}

func (r *RemoteServer) logger() *slog.Logger {
	if r == nil {
		return slog.Default()
	}
	if r.log != nil {
		return r.log
	}
	return appLogger(r.app)
}

// Enabled reports whether the LAN listener is running.
func (r *RemoteServer) Enabled() bool {
	if r == nil {
		return false
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.running
}

// Addr returns the active listener address, or empty when stopped.
func (r *RemoteServer) Addr() string {
	if r == nil {
		return ""
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.listener == nil {
		return ""
	}
	return r.listener.Addr().String()
}

// Clients counts authenticated remote connections.
func (r *RemoteServer) Clients() int {
	if r == nil {
		return 0
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	count := 0
	for conn := range r.conns {
		if conn.authenticated.Load() {
			count++
		}
	}
	return count
}

// Start binds the LAN listener and starts accepting phone connections.
func (r *RemoteServer) Start() error {
	if r == nil {
		return errors.New("remote server is nil")
	}
	r.mu.Lock()
	if r.closed {
		r.mu.Unlock()
		return errors.New("remote server is closed")
	}
	if r.running {
		r.mu.Unlock()
		return nil
	}
	r.mu.Unlock()

	if err := r.ensurePairing(); err != nil {
		return err
	}
	port := r.configuredPort()
	addr := r.addr
	if addr == "" {
		addr = fmt.Sprintf("0.0.0.0:%d", port)
	}
	listener, err := net.Listen("tcp4", addr)
	if err != nil {
		r.logger().Warn("phone remote listener unavailable", "addr", addr, "error", err)
		return err
	}

	r.mu.Lock()
	if r.closed {
		r.mu.Unlock()
		_ = listener.Close()
		return errors.New("remote server is closed")
	}
	if r.running {
		r.mu.Unlock()
		_ = listener.Close()
		return nil
	}
	r.listener = listener
	r.running = true
	r.mu.Unlock()

	actualPort := port
	if tcpAddr, ok := listener.Addr().(*net.TCPAddr); ok && tcpAddr.Port != 0 {
		actualPort = tcpAddr.Port
	}
	if !r.disableMDNS {
		mdns := newMDNSResponder(hostname(), actualPort, localIPv4Addresses())
		if mdnsErr := mdns.Start(); mdnsErr != nil {
			r.logger().Warn("phone remote mDNS responder unavailable", "error", mdnsErr)
		} else {
			r.mu.Lock()
			if r.running && r.listener == listener {
				r.mdns = mdns
				mdns = nil
			}
			r.mu.Unlock()
			if mdns != nil {
				mdns.Stop()
			}
		}
	}

	go r.acceptLoop(listener)
	return nil
}

// Stop closes the listener, every phone connection, and the mDNS responder.
func (r *RemoteServer) Stop() error {
	if r == nil {
		return nil
	}
	r.mu.Lock()
	listener := r.listener
	mdns := r.mdns
	r.listener = nil
	r.mdns = nil
	r.running = false
	conns := make([]*remoteConn, 0, len(r.conns))
	for conn := range r.conns {
		conns = append(conns, conn)
	}
	r.mu.Unlock()

	var closeErr error
	if listener != nil {
		if err := listener.Close(); err != nil && !errors.Is(err, net.ErrClosed) {
			closeErr = err
		}
	}
	for _, conn := range conns {
		conn.close()
	}
	if mdns != nil {
		mdns.Stop()
	}
	return closeErr
}

// Close stops the remote server permanently for daemon shutdown.
func (r *RemoteServer) Close() error {
	if r == nil {
		return nil
	}
	r.mu.Lock()
	r.closed = true
	r.mu.Unlock()
	return r.Stop()
}

// SetEnabled starts or stops the listener.
func (r *RemoteServer) SetEnabled(enabled bool) error {
	if enabled {
		return r.Start()
	}
	return r.Stop()
}

func (r *RemoteServer) acceptLoop(listener net.Listener) {
	for {
		conn, err := listener.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return
			}
			if temporary, ok := err.(interface{ Temporary() bool }); ok && temporary.Temporary() {
				continue
			}
			return
		}
		r.mu.Lock()
		if !r.running || r.listener != listener || r.closed {
			r.mu.Unlock()
			_ = conn.Close()
			return
		}
		client := newRemoteConn(r, conn)
		r.conns[client] = struct{}{}
		r.mu.Unlock()
		go client.serve()
	}
}

func (r *RemoteServer) removeConn(c *remoteConn) {
	r.mu.Lock()
	delete(r.conns, c)
	r.mu.Unlock()
}

// disconnectAll closes every live phone connection.
func (r *RemoteServer) disconnectAll() {
	r.mu.Lock()
	conns := make([]*remoteConn, 0, len(r.conns))
	for conn := range r.conns {
		conns = append(conns, conn)
	}
	r.mu.Unlock()
	for _, conn := range conns {
		conn.close()
	}
}

// ResetPairing rotates the pairing code and token and disconnects all phones.
func (r *RemoteServer) ResetPairing() error {
	if r == nil {
		return errors.New("remote server is nil")
	}
	if err := r.rotatePairing(); err != nil {
		return err
	}
	r.disconnectAll()
	return nil
}

func (r *RemoteServer) configuredPort() int {
	if r.app != nil && r.app.Store != nil {
		if settings := r.app.Store.Settings(); settings.RemotePort >= 1024 && settings.RemotePort <= 65535 {
			return settings.RemotePort
		}
	}
	return remoteDefaultPort
}

// Pair exchanges a pairing code for the persistent remote token.
func (r *RemoteServer) Pair(code string) (protocol.RemotePairResult, error) {
	unauthorized := coded(protocol.ErrorUnauthorized, "That pairing code isn't right.")
	if r == nil || !r.Enabled() {
		return protocol.RemotePairResult{}, unauthorized
	}
	storedCode, storedToken := r.pairingSecrets()
	normalized := normalizePairingCode(code)
	if storedCode == "" || storedToken == "" ||
		subtle.ConstantTimeCompare([]byte(normalized), []byte(storedCode)) != 1 {
		return protocol.RemotePairResult{}, unauthorized
	}
	return protocol.RemotePairResult{Token: storedToken, Protocol: protocol.Version, Name: hostname()}, nil
}

// Auth checks a previously issued token.
func (r *RemoteServer) Auth(token string) (protocol.RemoteHello, error) {
	unauthorized := coded(protocol.ErrorUnauthorized, "This phone isn't paired with this computer.")
	if r == nil || !r.Enabled() {
		return protocol.RemoteHello{}, unauthorized
	}
	_, storedToken := r.pairingSecrets()
	normalized := strings.ToLower(strings.TrimSpace(token))
	if storedToken == "" || subtle.ConstantTimeCompare([]byte(normalized), []byte(storedToken)) != 1 {
		return protocol.RemoteHello{}, unauthorized
	}
	return protocol.RemoteHello{OK: true, Protocol: protocol.Version, Name: hostname()}, nil
}

// Status reports listener state; code is omitted when disabled or redacted.
func (r *RemoteServer) Status(redactCode bool) protocol.RemoteStatus {
	if r == nil {
		return protocol.RemoteStatus{Protocol: protocol.Version, Name: hostname()}
	}
	enabled := r.Enabled()
	port := r.configuredPort()
	code := ""
	if enabled && !redactCode {
		storedCode, _ := r.pairingSecrets()
		code = storedCode
	}
	addresses := make([]string, 0)
	for _, ip := range localIPv4Addresses() {
		addresses = append(addresses, net.JoinHostPort(ip.String(), strconv.Itoa(port)))
	}
	return protocol.RemoteStatus{
		Enabled:   enabled,
		Port:      port,
		Code:      code,
		Name:      hostname(),
		Addresses: addresses,
		Clients:   r.Clients(),
		Protocol:  protocol.Version,
	}
}

func (r *RemoteServer) pairingSecrets() (code, token string) {
	if r == nil || r.app == nil || r.app.Store == nil {
		return "", ""
	}
	code, _ = r.app.Store.Setting(string(model.SettingRemoteCode))
	token, _ = r.app.Store.Setting(string(model.SettingRemoteToken))
	return code, token
}

func (r *RemoteServer) ensurePairing() error {
	if r == nil || r.app == nil || r.app.Store == nil {
		return nil
	}
	r.pairMu.Lock()
	defer r.pairMu.Unlock()
	kv := r.app.Store.KV()
	if code, _ := r.app.Store.Setting(string(model.SettingRemoteCode)); !validPairingCode(code) {
		next, err := generatePairingCode()
		if err != nil {
			return err
		}
		if err := kv.Set(string(model.SettingRemoteCode), next); err != nil {
			return err
		}
	}
	if token, _ := r.app.Store.Setting(string(model.SettingRemoteToken)); !validRemoteToken(token) {
		next, err := generateRemoteToken()
		if err != nil {
			return err
		}
		if err := kv.Set(string(model.SettingRemoteToken), next); err != nil {
			return err
		}
	}
	return nil
}

func (r *RemoteServer) rotatePairing() error {
	if r.app == nil || r.app.Store == nil {
		return nil
	}
	code, err := generatePairingCode()
	if err != nil {
		return err
	}
	token, err := generateRemoteToken()
	if err != nil {
		return err
	}
	r.pairMu.Lock()
	defer r.pairMu.Unlock()
	kv := r.app.Store.KV()
	if err := kv.Set(string(model.SettingRemoteCode), code); err != nil {
		return err
	}
	if err := kv.Set(string(model.SettingRemoteToken), token); err != nil {
		return err
	}
	return nil
}

func (r *RemoteServer) noteAuthFailure(ip string) bool {
	if r == nil {
		return false
	}
	r.rateMu.Lock()
	defer r.rateMu.Unlock()
	cutoff := time.Now().Add(-remoteAttemptWindow)
	list := r.ipFailures[ip]
	kept := list[:0]
	for _, at := range list {
		if at.After(cutoff) {
			kept = append(kept, at)
		}
	}
	kept = append(kept, time.Now())
	r.ipFailures[ip] = kept
	return len(kept) >= remoteMaxAttempts
}

func (r *RemoteServer) ipLocked(ip string) bool {
	if r == nil {
		return false
	}
	r.rateMu.Lock()
	defer r.rateMu.Unlock()
	cutoff := time.Now().Add(-remoteAttemptWindow)
	list := r.ipFailures[ip]
	kept := list[:0]
	for _, at := range list {
		if at.After(cutoff) {
			kept = append(kept, at)
		}
	}
	r.ipFailures[ip] = kept
	return len(kept) >= remoteMaxAttempts
}

func (r *RemoteServer) clearAuthFailures(ip string) {
	if r == nil {
		return
	}
	r.rateMu.Lock()
	delete(r.ipFailures, ip)
	r.rateMu.Unlock()
}

// remoteConn serves one phone connection over NDJSON.
type remoteConn struct {
	server *RemoteServer
	conn   net.Conn
	enc    *protocol.Encoder
	ip     string

	authenticated atomic.Bool

	writeMu   sync.Mutex
	closeOnce sync.Once

	mu         sync.Mutex
	failed     int
	subscribed bool
	sinkHandle int
}

func newRemoteConn(server *RemoteServer, conn net.Conn) *remoteConn {
	ip := conn.RemoteAddr().String()
	if host, _, err := net.SplitHostPort(ip); err == nil {
		ip = host
	}
	return &remoteConn{server: server, conn: conn, enc: protocol.NewEncoder(conn), ip: ip}
}

func (c *remoteConn) serve() {
	defer c.close()
	reader := bufio.NewReaderSize(c.conn, 4096)
	for {
		line, err := protocol.ReadLine(reader)
		if err != nil {
			if errors.Is(err, io.EOF) || errors.Is(err, net.ErrClosed) {
				return
			}
			c.server.logger().Warn("invalid remote request", "target", "rpc:framing", "error", err)
			c.writeResponse(protocol.Response{ID: 0, Error: &protocol.Error{Code: protocol.ErrorBadRequest, Message: err.Error()}})
			continue
		}
		request, err := decodeWireRequest(line)
		if err != nil {
			c.server.logger().Warn("invalid remote request", "target", "rpc:framing", "error", err)
			c.writeResponse(protocol.Response{ID: 0, Error: &protocol.Error{Code: protocol.ErrorBadRequest, Message: err.Error()}})
			continue
		}
		if !c.handle(request) {
			return
		}
	}
}

func (c *remoteConn) handle(request protocol.Request) bool {
	if !c.authenticated.Load() {
		switch request.Method {
		case protocol.MethodHello:
			result, rpcErr := c.dispatch(request)
			if rpcErr != nil {
				c.writeResponse(protocol.Response{ID: request.ID, Error: rpcErr})
			} else {
				c.writeResult(request.ID, result)
			}
			return true
		case protocol.MethodRemotePair, protocol.MethodRemoteAuth:
			return c.handleAuth(request)
		default:
			c.writeResponse(protocol.Response{ID: request.ID, Error: &protocol.Error{
				Code:    protocol.ErrorUnauthorized,
				Message: "Pair this phone before controlling this computer.",
			}})
			return false
		}
	}
	if !remoteAllowed[request.Method] {
		c.writeResponse(protocol.Response{ID: request.ID, Error: &protocol.Error{
			Code:    protocol.ErrorFailed,
			Message: "That action isn't available from the phone.",
		}})
		return true
	}
	if request.Method == protocol.MethodSubscribe {
		if _, err := decode[protocol.SubscribeParams](request.Params); err != nil {
			c.writeResponse(protocol.Response{ID: request.ID, Error: asProtocolError(err)})
			return true
		}
		c.subscribe()
		c.writeResult(request.ID, c.server.app.Snapshot())
		return true
	}
	result, rpcErr := c.dispatch(request)
	if rpcErr != nil {
		c.writeResponse(protocol.Response{ID: request.ID, Error: rpcErr})
		return true
	}
	c.writeResult(request.ID, result)
	return true
}

func (c *remoteConn) handleAuth(request protocol.Request) bool {
	if c.server.ipLocked(c.ip) {
		c.writeResponse(protocol.Response{ID: request.ID, Error: &protocol.Error{
			Code:    protocol.ErrorUnauthorized,
			Message: "This phone isn't paired with this computer.",
		}})
		return false
	}
	result, rpcErr := c.dispatch(request)
	if rpcErr != nil {
		c.writeResponse(protocol.Response{ID: request.ID, Error: rpcErr})
		if rpcErr.Code == protocol.ErrorUnauthorized {
			c.mu.Lock()
			c.failed++
			failed := c.failed
			c.mu.Unlock()
			locked := c.server.noteAuthFailure(c.ip)
			return failed < remoteMaxAttempts && !locked
		}
		return true
	}
	c.mu.Lock()
	c.failed = 0
	c.mu.Unlock()
	c.server.clearAuthFailures(c.ip)
	c.authenticated.Store(true)
	c.writeResult(request.ID, result)
	return true
}

func (c *remoteConn) dispatch(request protocol.Request) (any, *protocol.Error) {
	ctx := c.server.app.ctx
	if ctx == nil {
		ctx = context.Background()
	}
	return c.server.app.Dispatch(withRemoteOrigin(ctx), request.Method, request.Params)
}

func (c *remoteConn) subscribe() {
	app := c.server.app
	c.mu.Lock()
	if c.subscribed {
		c.mu.Unlock()
		return
	}
	c.subscribed = true
	if app.Bus != nil {
		c.sinkHandle = app.Bus.Attach(c)
	}
	c.mu.Unlock()
	if app.Server != nil {
		app.Server.addRemoteSubscriber()
	} else if app.Player != nil {
		app.Player.SetPositionCadence(250 * time.Millisecond)
	}
}

// Emit implements bus.Sink for one subscribed remote connection.
func (c *remoteConn) Emit(event string, data any) {
	raw, err := json.Marshal(data)
	if err != nil {
		c.server.logger().Warn("encoding remote event", "event", event, "error", err)
		return
	}
	if err := c.encode(protocol.Event{Event: event, Data: raw}); err != nil {
		c.close()
	}
}

func (c *remoteConn) writeResult(id uint64, result any) {
	raw := json.RawMessage("null")
	var err error
	switch result.(type) {
	case nil, protocol.Null, *protocol.Null:
	default:
		raw, err = json.Marshal(result)
	}
	if err != nil {
		c.writeResponse(protocol.Response{ID: id, Error: &protocol.Error{Code: protocol.ErrorFailed, Message: err.Error()}})
		return
	}
	c.writeResponse(protocol.Response{ID: id, Result: raw})
}

func (c *remoteConn) writeResponse(response protocol.Response) {
	if err := c.encode(response); err != nil {
		c.close()
	}
}

func (c *remoteConn) encode(value any) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	if err := c.conn.SetWriteDeadline(time.Now().Add(5 * time.Second)); err != nil {
		return err
	}
	err := c.enc.Encode(value)
	_ = c.conn.SetWriteDeadline(time.Time{})
	return err
}

func (c *remoteConn) close() {
	c.closeOnce.Do(func() {
		_ = c.conn.Close()
		c.server.removeConn(c)
		c.mu.Lock()
		subscribed := c.subscribed
		handle := c.sinkHandle
		c.subscribed = false
		c.mu.Unlock()
		if subscribed {
			app := c.server.app
			if app.Bus != nil {
				app.Bus.Detach(handle)
			}
			if app.Server != nil {
				app.Server.removeRemoteSubscriber()
			} else if app.Player != nil {
				app.Player.SetPositionCadence(time.Second)
			}
		}
	})
}

// addRemoteSubscriber counts a remote subscription toward Server.Clients and
// raises the position cadence.
func (s *Server) addRemoteSubscriber() {
	if s == nil {
		return
	}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.clients++
	app := s.app
	s.mu.Unlock()
	if app != nil && app.Player != nil {
		app.Player.SetPositionCadence(250 * time.Millisecond)
	}
}

// removeRemoteSubscriber drops a remote subscription and restores the idle cadence.
func (s *Server) removeRemoteSubscriber() {
	if s == nil {
		return
	}
	s.mu.Lock()
	if s.clients > 0 {
		s.clients--
	}
	noSubscribers := s.clients == 0
	app := s.app
	s.mu.Unlock()
	if noSubscribers && app != nil && app.Player != nil {
		app.Player.SetPositionCadence(time.Second)
	}
}

func normalizePairingCode(code string) string {
	code = strings.NewReplacer(" ", "", "-", "", "\t", "", "\n", "", "\r", "").Replace(code)
	return strings.ToUpper(code)
}

func validPairingCode(code string) bool {
	if len(code) != remotePairingCodeLen {
		return false
	}
	for i := 0; i < len(code); i++ {
		if strings.IndexByte(remotePairingAlphabet, code[i]) < 0 {
			return false
		}
	}
	return true
}

func validRemoteToken(token string) bool {
	if len(token) != remoteTokenBytes*2 {
		return false
	}
	for i := 0; i < len(token); i++ {
		ch := token[i]
		if (ch < '0' || ch > '9') && (ch < 'a' || ch > 'f') {
			return false
		}
	}
	return true
}

func generatePairingCode() (string, error) {
	var raw [remotePairingCodeLen]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", fmt.Errorf("generate pairing code: %w", err)
	}
	out := make([]byte, remotePairingCodeLen)
	for i, b := range raw {
		out[i] = remotePairingAlphabet[int(b)&31]
	}
	return string(out), nil
}

func generateRemoteToken() (string, error) {
	var raw [remoteTokenBytes]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", fmt.Errorf("generate remote token: %w", err)
	}
	return hex.EncodeToString(raw[:]), nil
}

func hostname() string {
	name, err := os.Hostname()
	if err != nil || strings.TrimSpace(name) == "" {
		return "ryotunes"
	}
	return name
}

func localIPv4Addresses() []net.IP {
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return nil
	}
	seen := make(map[string]struct{})
	out := make([]net.IP, 0)
	for _, addr := range addrs {
		var ip net.IP
		switch value := addr.(type) {
		case *net.IPNet:
			ip = value.IP
		case *net.IPAddr:
			ip = value.IP
		}
		ip4 := ip.To4()
		if ip4 == nil || ip4.IsLoopback() || ip4.IsUnspecified() {
			continue
		}
		key := ip4.String()
		if _, ok := seen[key]; ok {
			continue
		}
		seen[key] = struct{}{}
		out = append(out, ip4)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].String() < out[j].String() })
	return out
}
