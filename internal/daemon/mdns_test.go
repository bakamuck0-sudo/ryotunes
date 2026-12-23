package daemon

import (
	"encoding/binary"
	"net"
	"reflect"
	"testing"
)

func TestDNSNameEncodeDecodeAndCompression(t *testing.T) {
	encoded, err := encodeDNSName("Ryotunes on desk._ryotunes._tcp.local.")
	if err != nil {
		t.Fatal(err)
	}
	decoded, end, err := decodeDNSName(encoded, 0)
	if err != nil {
		t.Fatal(err)
	}
	if decoded != "Ryotunes on desk._ryotunes._tcp.local." {
		t.Fatalf("decoded = %q", decoded)
	}
	if end != len(encoded) {
		t.Fatalf("end = %d, want %d", end, len(encoded))
	}

	// A compression pointer to the name stored right after a 12-byte header.
	msg := make([]byte, 12, 12+len(encoded)+2)
	msg = append(msg, encoded...)
	pointerAt := len(msg)
	msg = append(msg, 0xC0, 0x0C)
	compressed, next, err := decodeDNSName(msg, pointerAt)
	if err != nil {
		t.Fatal(err)
	}
	if compressed != decoded {
		t.Fatalf("compressed decode = %q, want %q", compressed, decoded)
	}
	if next != pointerAt+2 {
		t.Fatalf("compressed end = %d, want %d", next, pointerAt+2)
	}

	// A pointer loop is rejected.
	loop := make([]byte, 14)
	loop[12] = 0xC0
	loop[13] = 0x0C
	if _, _, err := decodeDNSName(loop, 12); err == nil {
		t.Fatal("compression loop was not rejected")
	}
	if _, err := encodeDNSName("bad..name"); err == nil {
		t.Fatal("empty label was accepted")
	}
	if _, err := encodeDNSName(string(make([]byte, 64))); err == nil {
		t.Fatal("overlong label was accepted")
	}
}

func TestDNSPacketRoundTrip(t *testing.T) {
	packet := dnsPacket{
		ID:    7,
		Flags: dnsFlagResponse | dnsFlagAuthoritative,
		Questions: []dnsQuestion{
			{Name: "_ryotunes._tcp.local.", Type: dnsTypePTR, Class: dnsClassIN},
		},
		Answers: []dnsRecord{
			{Name: "_ryotunes._tcp.local.", Type: dnsTypePTR, Class: dnsClassIN, TTL: 120, PTR: "Ryotunes on desk._ryotunes._tcp.local."},
			{Name: "Ryotunes on desk._ryotunes._tcp.local.", Type: dnsTypeSRV, Class: dnsClassIN | dnsCacheFlush, TTL: 120,
				SRV: &dnsSRV{Priority: 1, Weight: 2, Port: 8765, Target: "desk.local."}},
			{Name: "Ryotunes on desk._ryotunes._tcp.local.", Type: dnsTypeTXT, Class: dnsClassIN | dnsCacheFlush, TTL: 120,
				TXT: []string{"proto=1", "name=desk", "v=1"}},
			{Name: "desk.local.", Type: dnsTypeA, Class: dnsClassIN | dnsCacheFlush, TTL: 120, A: net.IPv4(192, 168, 1, 20).To4()},
		},
	}
	encoded, err := encodeDNSPacket(packet)
	if err != nil {
		t.Fatal(err)
	}
	decoded, err := decodeDNSPacket(encoded)
	if err != nil {
		t.Fatal(err)
	}
	if decoded.ID != packet.ID || decoded.Flags != packet.Flags {
		t.Fatalf("header = %+v", decoded)
	}
	if !reflect.DeepEqual(decoded.Questions, packet.Questions) {
		t.Fatalf("questions = %+v", decoded.Questions)
	}
	if len(decoded.Answers) != len(packet.Answers) {
		t.Fatalf("answers = %d, want %d", len(decoded.Answers), len(packet.Answers))
	}
	ptr := decoded.Answers[0]
	if ptr.Type != dnsTypePTR || ptr.PTR != packet.Answers[0].PTR || ptr.TTL != 120 {
		t.Fatalf("ptr = %+v", ptr)
	}
	srv := decoded.Answers[1]
	if srv.SRV == nil || *srv.SRV != *packet.Answers[1].SRV {
		t.Fatalf("srv = %+v", srv.SRV)
	}
	txt := decoded.Answers[2]
	if !reflect.DeepEqual(txt.TXT, packet.Answers[2].TXT) {
		t.Fatalf("txt = %+v", txt.TXT)
	}
	a := decoded.Answers[3]
	if !a.A.Equal(packet.Answers[3].A) {
		t.Fatalf("a = %v", a.A)
	}
	if _, err := decodeDNSPacket(encoded[:8]); err == nil {
		t.Fatal("truncated packet was accepted")
	}
}

func TestMDNSResponderRecords(t *testing.T) {
	responder := newMDNSResponder("desk.local.", 8765, []net.IP{
		net.IPv4(192, 168, 1, 20),
		net.IPv4(127, 0, 0, 1),
		net.ParseIP("10.0.0.5"),
		net.IPv4(192, 168, 1, 20),
	})
	if responder.instanceFQDN() != "Ryotunes on desk._ryotunes._tcp.local." {
		t.Fatalf("instance fqdn = %q", responder.instanceFQDN())
	}
	if responder.hostFQDN() != "desk.local." {
		t.Fatalf("host fqdn = %q", responder.hostFQDN())
	}
	records := responder.buildRecords(mdnsTTL)
	if len(records) != 5 {
		t.Fatalf("records = %d, want 5 (PTR, SRV, TXT, 2 A)", len(records))
	}
	if records[0].Type != dnsTypePTR || records[0].Name != "_ryotunes._tcp.local." ||
		records[0].PTR != "Ryotunes on desk._ryotunes._tcp.local." || records[0].TTL != mdnsTTL {
		t.Fatalf("PTR = %+v", records[0])
	}
	if records[1].Type != dnsTypeSRV || records[1].SRV == nil || records[1].SRV.Port != 8765 ||
		records[1].SRV.Target != "desk.local." {
		t.Fatalf("SRV = %+v", records[1])
	}
	if records[2].Type != dnsTypeTXT || !reflect.DeepEqual(records[2].TXT, []string{"proto=1", "name=desk", "v=1"}) {
		t.Fatalf("TXT = %+v", records[2])
	}
	if records[3].Type != dnsTypeA || !records[3].A.Equal(net.IPv4(10, 0, 0, 5)) ||
		!records[4].A.Equal(net.IPv4(192, 168, 1, 20)) {
		t.Fatalf("A records = %+v / %+v", records[3], records[4])
	}
	if records[3].Name != "desk.local." || records[3].Class != dnsClassIN|dnsCacheFlush {
		t.Fatalf("A metadata = %+v", records[3])
	}
}

func encodeQuery(t *testing.T, id uint16, question dnsQuestion) []byte {
	t.Helper()
	data, err := encodeDNSPacket(dnsPacket{ID: id, Questions: []dnsQuestion{question}})
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestMDNSQueryHandling(t *testing.T) {
	responder := newMDNSResponder("desk", 8765, []net.IP{
		net.IPv4(192, 168, 1, 20),
		net.IPv4(10, 0, 0, 5),
	})

	// PTR query answers PTR and adds SRV/TXT/A as additionals.
	response, unicast, err := responder.handleQuery(encodeQuery(t, 0, dnsQuestion{
		Name: "_ryotunes._tcp.local.", Type: dnsTypePTR, Class: dnsClassIN,
	}))
	if err != nil {
		t.Fatal(err)
	}
	if unicast {
		t.Fatal("plain query was treated as unicast")
	}
	packet, err := decodeDNSPacket(response)
	if err != nil {
		t.Fatal(err)
	}
	if packet.ID != 0 || packet.Flags != dnsFlagResponse|dnsFlagAuthoritative {
		t.Fatalf("response header = %+v", packet)
	}
	if len(packet.Answers) != 1 || packet.Answers[0].Type != dnsTypePTR ||
		packet.Answers[0].PTR != "Ryotunes on desk._ryotunes._tcp.local." {
		t.Fatalf("PTR answers = %+v", packet.Answers)
	}
	additionalTypes := map[uint16]int{}
	for _, rec := range packet.Additionals {
		additionalTypes[rec.Type]++
	}
	if additionalTypes[dnsTypeSRV] != 1 || additionalTypes[dnsTypeTXT] != 1 || additionalTypes[dnsTypeA] != 2 {
		t.Fatalf("PTR additionals = %+v", packet.Additionals)
	}

	// SRV query answers SRV and additional A records.
	response, _, err = responder.handleQuery(encodeQuery(t, 0, dnsQuestion{
		Name: "Ryotunes on desk._ryotunes._tcp.local.", Type: dnsTypeSRV, Class: dnsClassIN,
	}))
	if err != nil {
		t.Fatal(err)
	}
	packet, err = decodeDNSPacket(response)
	if err != nil {
		t.Fatal(err)
	}
	if len(packet.Answers) != 1 || packet.Answers[0].Type != dnsTypeSRV ||
		packet.Answers[0].SRV.Port != 8765 || packet.Answers[0].SRV.Target != "desk.local." {
		t.Fatalf("SRV answers = %+v", packet.Answers)
	}
	if len(packet.Additionals) != 2 {
		t.Fatalf("SRV additionals = %+v", packet.Additionals)
	}

	// TXT query answers TXT.
	response, _, err = responder.handleQuery(encodeQuery(t, 0, dnsQuestion{
		Name: "Ryotunes on desk._ryotunes._tcp.local.", Type: dnsTypeTXT, Class: dnsClassIN,
	}))
	if err != nil {
		t.Fatal(err)
	}
	packet, err = decodeDNSPacket(response)
	if err != nil {
		t.Fatal(err)
	}
	if len(packet.Answers) != 1 || packet.Answers[0].Type != dnsTypeTXT ||
		!reflect.DeepEqual(packet.Answers[0].TXT, []string{"proto=1", "name=desk", "v=1"}) {
		t.Fatalf("TXT answers = %+v", packet.Answers)
	}

	// A query answers every non-loopback IPv4 address.
	response, _, err = responder.handleQuery(encodeQuery(t, 0, dnsQuestion{
		Name: "desk.local.", Type: dnsTypeA, Class: dnsClassIN,
	}))
	if err != nil {
		t.Fatal(err)
	}
	packet, err = decodeDNSPacket(response)
	if err != nil {
		t.Fatal(err)
	}
	if len(packet.Answers) != 2 {
		t.Fatalf("A answers = %+v", packet.Answers)
	}
	if !packet.Answers[0].A.Equal(net.IPv4(10, 0, 0, 5)) || !packet.Answers[1].A.Equal(net.IPv4(192, 168, 1, 20)) {
		t.Fatalf("A addresses = %v / %v", packet.Answers[0].A, packet.Answers[1].A)
	}

	// ANY on the service type answers PTR; QU asks for a unicast reply echoing the ID.
	response, unicast, err = responder.handleQuery(encodeQuery(t, 42, dnsQuestion{
		Name: "_ryotunes._tcp.local.", Type: dnsTypeANY, Class: dnsClassIN | dnsCacheFlush,
	}))
	if err != nil {
		t.Fatal(err)
	}
	if !unicast {
		t.Fatal("QU query did not request unicast")
	}
	packet, err = decodeDNSPacket(response)
	if err != nil {
		t.Fatal(err)
	}
	if packet.ID != 42 {
		t.Fatalf("unicast response ID = %d, want 42", packet.ID)
	}
	if len(packet.Answers) != 1 || packet.Answers[0].Type != dnsTypePTR {
		t.Fatalf("ANY PTR answers = %+v", packet.Answers)
	}

	// ANY on the instance answers SRV and TXT.
	response, _, err = responder.handleQuery(encodeQuery(t, 0, dnsQuestion{
		Name: "Ryotunes on desk._ryotunes._tcp.local.", Type: dnsTypeANY, Class: dnsClassANY,
	}))
	if err != nil {
		t.Fatal(err)
	}
	packet, err = decodeDNSPacket(response)
	if err != nil {
		t.Fatal(err)
	}
	if len(packet.Answers) != 2 || packet.Answers[0].Type != dnsTypeSRV || packet.Answers[1].Type != dnsTypeTXT {
		t.Fatalf("ANY instance answers = %+v", packet.Answers)
	}

	// Queries for other names and responses are ignored.
	if response, _, err := responder.handleQuery(encodeQuery(t, 0, dnsQuestion{
		Name: "_other._tcp.local.", Type: dnsTypePTR, Class: dnsClassIN,
	})); err != nil || response != nil {
		t.Fatalf("unrelated query response = %v err = %v", response, err)
	}
	responseQuery := encodeQuery(t, 0, dnsQuestion{Name: "_ryotunes._tcp.local.", Type: dnsTypePTR, Class: dnsClassIN})
	responseQuery[2] |= 0x80
	if response, _, err := responder.handleQuery(responseQuery); err != nil || response != nil {
		t.Fatalf("response packet was answered: %v err = %v", response, err)
	}
	if _, _, err := responder.handleQuery([]byte{1, 2, 3}); err == nil {
		t.Fatal("malformed query was accepted")
	}
}

func TestMDNSAnnouncementAndGoodbye(t *testing.T) {
	responder := newMDNSResponder("desk", 8765, []net.IP{net.IPv4(192, 168, 1, 20)})
	announce, err := decodeDNSPacket(responder.announcement())
	if err != nil {
		t.Fatal(err)
	}
	if announce.Flags != dnsFlagResponse|dnsFlagAuthoritative {
		t.Fatalf("announce flags = %#x", announce.Flags)
	}
	if len(announce.Answers) != 4 {
		t.Fatalf("announce answers = %d, want 4", len(announce.Answers))
	}
	for _, rec := range announce.Answers {
		if rec.TTL != mdnsTTL {
			t.Fatalf("announce record %+v has TTL %d", rec, rec.TTL)
		}
	}
	goodbye, err := decodeDNSPacket(responder.goodbye())
	if err != nil {
		t.Fatal(err)
	}
	if len(goodbye.Answers) != 4 {
		t.Fatalf("goodbye answers = %d, want 4", len(goodbye.Answers))
	}
	for _, rec := range goodbye.Answers {
		if rec.TTL != 0 {
			t.Fatalf("goodbye record %+v has TTL %d", rec, rec.TTL)
		}
	}
}

func TestMDNSPacketDecodeCompressedAnswer(t *testing.T) {
	// Response with an A answer whose owner name is a compression pointer to the question name.
	question := dnsQuestion{Name: "desk.local.", Type: dnsTypeA, Class: dnsClassIN}
	encodedQuestion, err := encodeDNSName(question.Name)
	if err != nil {
		t.Fatal(err)
	}
	msg := make([]byte, 12)
	binary.BigEndian.PutUint16(msg[2:4], dnsFlagResponse|dnsFlagAuthoritative)
	binary.BigEndian.PutUint16(msg[4:6], 1)
	binary.BigEndian.PutUint16(msg[6:8], 1)
	msg = append(msg, encodedQuestion...)
	msg = binary.BigEndian.AppendUint16(msg, question.Type)
	msg = binary.BigEndian.AppendUint16(msg, question.Class)
	// Answer owner is a pointer back to offset 12.
	msg = append(msg, 0xC0, 0x0C)
	msg = binary.BigEndian.AppendUint16(msg, dnsTypeA)
	msg = binary.BigEndian.AppendUint16(msg, dnsClassIN|dnsCacheFlush)
	msg = binary.BigEndian.AppendUint32(msg, 120)
	msg = binary.BigEndian.AppendUint16(msg, 4)
	msg = append(msg, 192, 168, 1, 20)

	packet, err := decodeDNSPacket(msg)
	if err != nil {
		t.Fatal(err)
	}
	if len(packet.Answers) != 1 {
		t.Fatalf("answers = %+v", packet.Answers)
	}
	answer := packet.Answers[0]
	if answer.Name != "desk.local." || answer.Type != dnsTypeA || !answer.A.Equal(net.IPv4(192, 168, 1, 20)) {
		t.Fatalf("compressed answer = %+v", answer)
	}
}
