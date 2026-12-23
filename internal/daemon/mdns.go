package daemon

import (
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"sort"
	"strings"
	"sync"
)

const (
	dnsTypeA    uint16 = 1
	dnsTypePTR  uint16 = 12
	dnsTypeTXT  uint16 = 16
	dnsTypeAAAA uint16 = 28
	dnsTypeSRV  uint16 = 33
	dnsTypeANY  uint16 = 255

	dnsClassIN  uint16 = 1
	dnsClassANY uint16 = 255

	dnsFlagResponse       uint16 = 0x8000
	dnsFlagAuthoritative  uint16 = 0x0400
	dnsFlagRecursionAvail uint16 = 0x0080
	dnsCacheFlush         uint16 = 0x8000

	mdnsServiceType           = "_ryotunes._tcp.local."
	mdnsServiceInstancePrefix = "Ryotunes on "
	mdnsTTL                   = 120
)

var (
	mdnsGroupIPv4 = net.IPv4(224, 0, 0, 251)
	mdnsGroupAddr = &net.UDPAddr{IP: mdnsGroupIPv4, Port: 5353}
)

type dnsQuestion struct {
	Name  string
	Type  uint16
	Class uint16
}

type dnsSRV struct {
	Priority uint16
	Weight   uint16
	Port     uint16
	Target   string
}

type dnsRecord struct {
	Name  string
	Type  uint16
	Class uint16
	TTL   uint32

	PTR  string
	SRV  *dnsSRV
	TXT  []string
	A    net.IP
	Data []byte
}

type dnsPacket struct {
	ID          uint16
	Flags       uint16
	Questions   []dnsQuestion
	Answers     []dnsRecord
	Authorities []dnsRecord
	Additionals []dnsRecord
}

func encodeDNSName(name string) ([]byte, error) {
	name = strings.TrimSuffix(name, ".")
	if name == "" {
		return []byte{0}, nil
	}
	out := make([]byte, 0, len(name)+2)
	for _, label := range strings.Split(name, ".") {
		if label == "" {
			return nil, errors.New("empty DNS label")
		}
		if len(label) > 63 {
			return nil, errors.New("DNS label exceeds 63 bytes")
		}
		out = append(out, byte(len(label)))
		out = append(out, label...)
	}
	out = append(out, 0)
	return out, nil
}

func decodeDNSName(msg []byte, offset int) (string, int, error) {
	if offset < 0 || offset >= len(msg) {
		return "", 0, errors.New("DNS name offset out of range")
	}
	labels := make([]string, 0, 4)
	pos := offset
	end := offset
	jumped := false
	for steps := 0; steps < 128; steps++ {
		if pos >= len(msg) {
			return "", 0, errors.New("truncated DNS name")
		}
		length := int(msg[pos])
		switch {
		case length == 0:
			if !jumped {
				end = pos + 1
			}
			name := strings.Join(labels, ".")
			if name != "" {
				name += "."
			}
			return name, end, nil
		case length&0xC0 == 0xC0:
			if pos+1 >= len(msg) {
				return "", 0, errors.New("truncated DNS compression pointer")
			}
			pointer := int(length&0x3F)<<8 | int(msg[pos+1])
			if pointer >= len(msg) {
				return "", 0, errors.New("DNS compression pointer out of range")
			}
			if !jumped {
				end = pos + 2
				jumped = true
			}
			pos = pointer
		case length&0xC0 != 0:
			return "", 0, errors.New("unsupported DNS label type")
		default:
			if pos+1+length > len(msg) {
				return "", 0, errors.New("truncated DNS label")
			}
			labels = append(labels, string(msg[pos+1:pos+1+length]))
			pos += 1 + length
		}
	}
	return "", 0, errors.New("DNS name compression loop")
}

func encodeRecordData(rec dnsRecord) ([]byte, error) {
	switch rec.Type {
	case dnsTypeA:
		ip := rec.A.To4()
		if ip == nil {
			return nil, errors.New("A record requires an IPv4 address")
		}
		return append([]byte(nil), ip...), nil
	case dnsTypePTR:
		return encodeDNSName(rec.PTR)
	case dnsTypeSRV:
		if rec.SRV == nil {
			return nil, errors.New("SRV record requires data")
		}
		target, err := encodeDNSName(rec.SRV.Target)
		if err != nil {
			return nil, err
		}
		out := make([]byte, 6, 6+len(target))
		binary.BigEndian.PutUint16(out[0:2], rec.SRV.Priority)
		binary.BigEndian.PutUint16(out[2:4], rec.SRV.Weight)
		binary.BigEndian.PutUint16(out[4:6], rec.SRV.Port)
		return append(out, target...), nil
	case dnsTypeTXT:
		out := make([]byte, 0, len(rec.TXT)*8)
		for _, text := range rec.TXT {
			if len(text) > 255 {
				return nil, errors.New("TXT string exceeds 255 bytes")
			}
			out = append(out, byte(len(text)))
			out = append(out, text...)
		}
		return out, nil
	default:
		if rec.Data != nil {
			return append([]byte(nil), rec.Data...), nil
		}
		return nil, fmt.Errorf("unsupported DNS record type %d", rec.Type)
	}
}

func decodeRecordData(rec *dnsRecord, msg []byte, offset, length int) error {
	end := offset + length
	if end > len(msg) {
		return errors.New("truncated DNS record data")
	}
	switch rec.Type {
	case dnsTypeA:
		if length != 4 {
			return errors.New("invalid A record length")
		}
		rec.A = net.IPv4(msg[offset], msg[offset+1], msg[offset+2], msg[offset+3]).To4()
	case dnsTypePTR:
		name, _, err := decodeDNSName(msg, offset)
		if err != nil {
			return err
		}
		rec.PTR = name
	case dnsTypeSRV:
		if length < 7 {
			return errors.New("truncated SRV record")
		}
		rec.SRV = &dnsSRV{
			Priority: binary.BigEndian.Uint16(msg[offset : offset+2]),
			Weight:   binary.BigEndian.Uint16(msg[offset+2 : offset+4]),
			Port:     binary.BigEndian.Uint16(msg[offset+4 : offset+6]),
		}
		target, _, err := decodeDNSName(msg, offset+6)
		if err != nil {
			return err
		}
		rec.SRV.Target = target
	case dnsTypeTXT:
		pos := offset
		for pos < end {
			size := int(msg[pos])
			pos++
			if pos+size > end {
				return errors.New("truncated TXT record")
			}
			rec.TXT = append(rec.TXT, string(msg[pos:pos+size]))
			pos += size
		}
	default:
		rec.Data = append([]byte(nil), msg[offset:end]...)
	}
	return nil
}

func encodeDNSPacket(packet dnsPacket) ([]byte, error) {
	out := make([]byte, 12, 256)
	binary.BigEndian.PutUint16(out[0:2], packet.ID)
	binary.BigEndian.PutUint16(out[2:4], packet.Flags)
	binary.BigEndian.PutUint16(out[4:6], uint16(len(packet.Questions)))
	binary.BigEndian.PutUint16(out[6:8], uint16(len(packet.Answers)))
	binary.BigEndian.PutUint16(out[8:10], uint16(len(packet.Authorities)))
	binary.BigEndian.PutUint16(out[10:12], uint16(len(packet.Additionals)))
	for _, question := range packet.Questions {
		name, err := encodeDNSName(question.Name)
		if err != nil {
			return nil, err
		}
		out = append(out, name...)
		out = binary.BigEndian.AppendUint16(out, question.Type)
		out = binary.BigEndian.AppendUint16(out, question.Class)
	}
	for _, group := range [][]dnsRecord{packet.Answers, packet.Authorities, packet.Additionals} {
		for _, rec := range group {
			name, err := encodeDNSName(rec.Name)
			if err != nil {
				return nil, err
			}
			data, err := encodeRecordData(rec)
			if err != nil {
				return nil, err
			}
			out = append(out, name...)
			out = binary.BigEndian.AppendUint16(out, rec.Type)
			out = binary.BigEndian.AppendUint16(out, rec.Class)
			out = binary.BigEndian.AppendUint32(out, rec.TTL)
			out = binary.BigEndian.AppendUint16(out, uint16(len(data)))
			out = append(out, data...)
		}
	}
	return out, nil
}

func decodeDNSPacket(data []byte) (dnsPacket, error) {
	if len(data) < 12 {
		return dnsPacket{}, errors.New("truncated DNS header")
	}
	packet := dnsPacket{
		ID:    binary.BigEndian.Uint16(data[0:2]),
		Flags: binary.BigEndian.Uint16(data[2:4]),
	}
	counts := [4]int{
		int(binary.BigEndian.Uint16(data[4:6])),
		int(binary.BigEndian.Uint16(data[6:8])),
		int(binary.BigEndian.Uint16(data[8:10])),
		int(binary.BigEndian.Uint16(data[10:12])),
	}
	offset := 12
	for i := 0; i < counts[0]; i++ {
		name, next, err := decodeDNSName(data, offset)
		if err != nil {
			return dnsPacket{}, err
		}
		if next+4 > len(data) {
			return dnsPacket{}, errors.New("truncated DNS question")
		}
		packet.Questions = append(packet.Questions, dnsQuestion{
			Name:  name,
			Type:  binary.BigEndian.Uint16(data[next : next+2]),
			Class: binary.BigEndian.Uint16(data[next+2 : next+4]),
		})
		offset = next + 4
	}
	sections := []*[]dnsRecord{&packet.Answers, &packet.Authorities, &packet.Additionals}
	for section, count := range counts[1:] {
		for i := 0; i < count; i++ {
			name, next, err := decodeDNSName(data, offset)
			if err != nil {
				return dnsPacket{}, err
			}
			if next+10 > len(data) {
				return dnsPacket{}, errors.New("truncated DNS record header")
			}
			rec := dnsRecord{
				Name:  name,
				Type:  binary.BigEndian.Uint16(data[next : next+2]),
				Class: binary.BigEndian.Uint16(data[next+2 : next+4]),
				TTL:   binary.BigEndian.Uint32(data[next+4 : next+8]),
			}
			rdlength := int(binary.BigEndian.Uint16(data[next+8 : next+10]))
			rdataStart := next + 10
			if err := decodeRecordData(&rec, data, rdataStart, rdlength); err != nil {
				return dnsPacket{}, err
			}
			*sections[section] = append(*sections[section], rec)
			offset = rdataStart + rdlength
		}
	}
	return packet, nil
}

// MDNSResponder advertises the phone remote service on the local network.
type MDNSResponder struct {
	hostname  string
	port      int
	addresses []net.IP

	mu      sync.Mutex
	conns   []*net.UDPConn
	send    *net.UDPConn
	started bool
	done    chan struct{}
	wg      sync.WaitGroup
}

func newMDNSResponder(hostname string, port int, addresses []net.IP) *MDNSResponder {
	clean := strings.TrimSuffix(strings.TrimSpace(hostname), ".")
	clean = strings.TrimSuffix(clean, ".local")
	if clean == "" {
		clean = "ryotunes"
	}
	filtered := make([]net.IP, 0, len(addresses))
	seen := make(map[string]bool)
	for _, ip := range addresses {
		ip4 := ip.To4()
		if ip4 == nil || ip4.IsLoopback() || ip4.IsUnspecified() {
			continue
		}
		key := ip4.String()
		if seen[key] {
			continue
		}
		seen[key] = true
		filtered = append(filtered, ip4)
	}
	sort.Slice(filtered, func(i, j int) bool { return filtered[i].String() < filtered[j].String() })
	return &MDNSResponder{hostname: clean, port: port, addresses: filtered}
}

func (r *MDNSResponder) instanceName() string {
	return mdnsServiceInstancePrefix + r.hostname
}

func (r *MDNSResponder) instanceFQDN() string {
	return r.instanceName() + "." + mdnsServiceType
}

func (r *MDNSResponder) hostFQDN() string {
	return r.hostname + ".local."
}

func (r *MDNSResponder) buildRecords(ttl uint32) []dnsRecord {
	records := make([]dnsRecord, 0, 3+len(r.addresses))
	records = append(records,
		dnsRecord{
			Name:  mdnsServiceType,
			Type:  dnsTypePTR,
			Class: dnsClassIN,
			TTL:   ttl,
			PTR:   r.instanceFQDN(),
		},
		dnsRecord{
			Name:  r.instanceFQDN(),
			Type:  dnsTypeSRV,
			Class: dnsClassIN | dnsCacheFlush,
			TTL:   ttl,
			SRV: &dnsSRV{
				Port:   uint16(r.port),
				Target: r.hostFQDN(),
			},
		},
		dnsRecord{
			Name:  r.instanceFQDN(),
			Type:  dnsTypeTXT,
			Class: dnsClassIN | dnsCacheFlush,
			TTL:   ttl,
			TXT:   []string{"proto=1", "name=" + r.hostname, "v=1"},
		},
	)
	for _, ip := range r.addresses {
		records = append(records, dnsRecord{
			Name:  r.hostFQDN(),
			Type:  dnsTypeA,
			Class: dnsClassIN | dnsCacheFlush,
			TTL:   ttl,
			A:     ip,
		})
	}
	return records
}

func (r *MDNSResponder) announcement() []byte {
	packet := dnsPacket{
		Flags:   dnsFlagResponse | dnsFlagAuthoritative,
		Answers: r.buildRecords(mdnsTTL),
	}
	data, err := encodeDNSPacket(packet)
	if err != nil {
		return nil
	}
	return data
}

func (r *MDNSResponder) goodbye() []byte {
	packet := dnsPacket{
		Flags:   dnsFlagResponse | dnsFlagAuthoritative,
		Answers: r.buildRecords(0),
	}
	data, err := encodeDNSPacket(packet)
	if err != nil {
		return nil
	}
	return data
}

// handleQuery answers one mDNS query packet. unicast reports the QU bit.
func (r *MDNSResponder) handleQuery(data []byte) (response []byte, unicast bool, err error) {
	query, err := decodeDNSPacket(data)
	if err != nil {
		return nil, false, err
	}
	if query.Flags&dnsFlagResponse != 0 {
		return nil, false, nil
	}
	all := r.buildRecords(mdnsTTL)
	byType := make(map[uint16]dnsRecord, len(all))
	ptrRecord := dnsRecord{}
	aRecords := make([]dnsRecord, 0, len(r.addresses))
	for _, rec := range all {
		switch rec.Type {
		case dnsTypePTR:
			ptrRecord = rec
		case dnsTypeA:
			aRecords = append(aRecords, rec)
		default:
			byType[rec.Type] = rec
		}
	}

	serviceName := canonicalDNSName(mdnsServiceType)
	instanceName := canonicalDNSName(r.instanceFQDN())
	hostName := canonicalDNSName(r.hostFQDN())

	var answers []dnsRecord
	var additionals []dnsRecord
	seen := make(map[string]bool)
	add := func(dst *[]dnsRecord, rec dnsRecord) {
		key := fmt.Sprintf("%d|%s", rec.Type, canonicalDNSName(rec.Name))
		if rec.Type == dnsTypeA {
			key += "|" + rec.A.String()
		}
		if seen[key] {
			return
		}
		seen[key] = true
		*dst = append(*dst, rec)
	}

	for _, question := range query.Questions {
		if question.Class&dnsCacheFlush != 0 {
			unicast = true
		}
		class := question.Class & 0x7FFF
		if class != dnsClassIN && class != dnsClassANY {
			continue
		}
		name := canonicalDNSName(question.Name)
		switch name {
		case serviceName:
			if question.Type == dnsTypePTR || question.Type == dnsTypeANY {
				if ptrRecord.Type != 0 {
					add(&answers, ptrRecord)
					if srv, ok := byType[dnsTypeSRV]; ok {
						add(&additionals, srv)
					}
					if txt, ok := byType[dnsTypeTXT]; ok {
						add(&additionals, txt)
					}
					for _, a := range aRecords {
						add(&additionals, a)
					}
				}
			}
		case instanceName:
			if question.Type == dnsTypeSRV || question.Type == dnsTypeANY {
				if srv, ok := byType[dnsTypeSRV]; ok {
					add(&answers, srv)
					for _, a := range aRecords {
						add(&additionals, a)
					}
				}
			}
			if question.Type == dnsTypeTXT || question.Type == dnsTypeANY {
				if txt, ok := byType[dnsTypeTXT]; ok {
					add(&answers, txt)
				}
			}
		case hostName:
			if question.Type == dnsTypeA || question.Type == dnsTypeANY {
				for _, a := range aRecords {
					add(&answers, a)
				}
			}
		}
	}
	if len(answers) == 0 {
		return nil, unicast, nil
	}
	responseID := uint16(0)
	if unicast {
		responseID = query.ID
	}
	packet := dnsPacket{
		ID:          responseID,
		Flags:       dnsFlagResponse | dnsFlagAuthoritative,
		Answers:     answers,
		Additionals: additionals,
	}
	response, err = encodeDNSPacket(packet)
	if err != nil {
		return nil, unicast, err
	}
	return response, unicast, nil
}

func canonicalDNSName(name string) string {
	return strings.ToLower(strings.TrimSuffix(strings.TrimSpace(name), ".")) + "."
}

// Start joins the mDNS group on IPv4 interfaces, announces, and answers queries.
func (r *MDNSResponder) Start() error {
	if r == nil {
		return errors.New("mDNS responder is nil")
	}
	r.mu.Lock()
	if r.started {
		r.mu.Unlock()
		return nil
	}
	r.mu.Unlock()

	var conns []*net.UDPConn
	ifaces, err := net.Interfaces()
	if err == nil {
		for _, iface := range ifaces {
			if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagMulticast == 0 {
				continue
			}
			if !ifaceHasIPv4(&iface) {
				continue
			}
			conn, listenErr := net.ListenMulticastUDP("udp4", &iface, mdnsGroupAddr)
			if listenErr != nil {
				continue
			}
			conns = append(conns, conn)
		}
	}
	if len(conns) == 0 {
		return errors.New("no IPv4 multicast interface available for mDNS")
	}
	sendConn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero, Port: 0})
	if err != nil {
		for _, conn := range conns {
			_ = conn.Close()
		}
		return err
	}

	r.mu.Lock()
	if r.started {
		r.mu.Unlock()
		_ = sendConn.Close()
		for _, conn := range conns {
			_ = conn.Close()
		}
		return nil
	}
	r.started = true
	r.conns = conns
	r.send = sendConn
	r.done = make(chan struct{})
	done := r.done
	r.mu.Unlock()

	for _, conn := range conns {
		r.wg.Add(1)
		go func(conn *net.UDPConn) {
			defer r.wg.Done()
			r.readLoop(conn, done)
		}(conn)
	}
	r.sendPacket(r.announcement())
	return nil
}

func ifaceHasIPv4(iface *net.Interface) bool {
	addrs, err := iface.Addrs()
	if err != nil {
		return false
	}
	for _, addr := range addrs {
		if ipNet, ok := addr.(*net.IPNet); ok && ipNet.IP.To4() != nil {
			return true
		}
	}
	return false
}

func (r *MDNSResponder) readLoop(conn *net.UDPConn, done <-chan struct{}) {
	buf := make([]byte, 9000)
	for {
		n, src, err := conn.ReadFromUDP(buf)
		if err != nil {
			select {
			case <-done:
				return
			default:
			}
			if errors.Is(err, net.ErrClosed) {
				return
			}
			continue
		}
		data := append([]byte(nil), buf[:n]...)
		response, unicast, handleErr := r.handleQuery(data)
		if handleErr != nil || len(response) == 0 {
			continue
		}
		if unicast && src != nil {
			_, _ = conn.WriteToUDP(response, src)
			continue
		}
		r.sendPacket(response)
	}
}

func (r *MDNSResponder) sendPacket(data []byte) {
	if len(data) == 0 {
		return
	}
	r.mu.Lock()
	send := r.send
	r.mu.Unlock()
	if send == nil {
		return
	}
	_, _ = send.WriteToUDP(data, mdnsGroupAddr)
}

// Stop sends a TTL-zero goodbye and closes the multicast sockets.
func (r *MDNSResponder) Stop() {
	if r == nil {
		return
	}
	r.mu.Lock()
	if !r.started {
		r.mu.Unlock()
		return
	}
	r.started = false
	done := r.done
	conns := r.conns
	r.conns = nil
	r.done = nil
	r.mu.Unlock()

	r.sendPacket(r.goodbye())
	if done != nil {
		close(done)
	}
	for _, conn := range conns {
		_ = conn.Close()
	}
	r.mu.Lock()
	send := r.send
	r.send = nil
	r.mu.Unlock()
	if send != nil {
		_ = send.Close()
	}
	r.wg.Wait()
}
