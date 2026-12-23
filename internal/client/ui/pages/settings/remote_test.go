package settings

import (
	"image"
	"strings"
	"testing"

	"github.com/ryoku-dev/ryotunes/internal/client/state"
	"github.com/ryoku-dev/ryotunes/internal/client/ui/env"
	"github.com/ryoku-dev/ryotunes/internal/model"
	"github.com/ryoku-dev/ryotunes/internal/protocol"
)

func TestFormatPairingCode(t *testing.T) {
	tests := []struct {
		name, code, want string
	}{
		{name: "eight characters", code: "ABCDEFGH", want: "ABCD-EFGH"},
		{name: "already grouped", code: "abcd-efgh", want: "ABCD-EFGH"},
		{name: "spaces", code: " abcd efgh ", want: "ABCD-EFGH"},
		{name: "short", code: "abc", want: "ABC"},
		{name: "empty", code: "", want: ""},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if got := formatPairingCode(test.code); got != test.want {
				t.Fatalf("formatPairingCode(%q) = %q, want %q", test.code, got, test.want)
			}
		})
	}
	if got := pairingCodeLabel(""); got != "—" {
		t.Fatalf("pairingCodeLabel(empty) = %q, want the placeholder", got)
	}
}

func TestRemoteCaption(t *testing.T) {
	enabled := remoteCaption(true)
	if enabled != "Control playback on this computer from Ryotunes on your iPhone. Only devices on your local network can connect." {
		t.Fatalf("enabled caption = %q", enabled)
	}
	disabled := remoteCaption(false)
	if disabled == enabled || !strings.Contains(disabled, "pairing code") || !strings.Contains(disabled, "iPhone") {
		t.Fatalf("disabled caption = %q", disabled)
	}
}

func TestRemoteSettingsDefaultsAndSection(t *testing.T) {
	if got := settingDefaults[model.SettingRemoteControl]; got != "false" {
		t.Fatalf("remote_control default = %q, want false", got)
	}
	if got := settingDefaults[model.SettingRemotePort]; got != "8765" {
		t.Fatalf("remote_port default = %q, want 8765", got)
	}
	keys := map[model.SettingKey]bool{}
	for _, key := range settingDefaultKeys {
		keys[key] = true
	}
	if !keys[model.SettingRemoteControl] || !keys[model.SettingRemotePort] {
		t.Fatal("remote settings are missing from settingDefaultKeys")
	}
	index := sectionIndex("remote")
	if sections[index].id != "remote" || sections[index].title != "Phone remote" {
		t.Fatalf("remote section = %+v", sections[index])
	}
	if index != sectionIndex("integrations")+1 {
		t.Fatalf("remote section index = %d, want right after integrations", index)
	}
	if sections[index].number != "05."+intString(index+1) {
		t.Fatalf("remote section number = %q", sections[index].number)
	}
}

func TestChangedCountsRemoteSettings(t *testing.T) {
	p := New(env.Route{Kind: env.RouteSettings}).(*page)
	snapshot := state.State{Settings: model.SettingsSnapshot{
		string(model.SettingRemoteControl): "true",
		string(model.SettingRemotePort):    "9000",
	}}
	if got := p.changedCount(snapshot); got != 2 {
		t.Fatalf("changedCount = %d, want 2 (remote_control, remote_port)", got)
	}
	snapshot.Settings[string(model.SettingRemotePort)] = "8765"
	if got := p.changedCount(snapshot); got != 1 {
		t.Fatalf("changedCount with the default port = %d, want 1", got)
	}
}

func TestRemoteSectionRowsFollowEnabledState(t *testing.T) {
	h := newHarness(t, image.Pt(900, 1200))
	h.page.remote.loaded = true
	h.page.remote.status = protocol.RemoteStatus{
		Enabled: false, Port: 8765, Addresses: []string{"192.168.1.5:8765"},
	}
	h.frame(h.section("remote"))
	rows := h.page.rows[sectionIndex("remote")]
	if len(rows) != 2 {
		t.Fatalf("disabled section has %d rows, want the toggle and the caption", len(rows))
	}

	h2 := newHarness(t, image.Pt(900, 1200))
	h2.env.Store.SetSetting(string(model.SettingRemoteControl), "true")
	h2.page.remote.loaded = true
	h2.page.remote.status = protocol.RemoteStatus{
		Enabled: true, Port: 8765, Code: "ABCDEFGH",
		Name: "studio", Addresses: []string{"192.168.1.5:8765"}, Clients: 2, Protocol: 1,
	}
	h2.frame(h2.section("remote"))
	rows = h2.page.rows[sectionIndex("remote")]
	if len(rows) != 6 {
		t.Fatalf("enabled section has %d rows, want toggle, code, addresses, phones, new code and caption", len(rows))
	}
}

func TestApplyRemoteStatusSyncsTheSettingsSnapshot(t *testing.T) {
	h := newHarness(t, image.Pt(900, 1200))
	h.page.pendingSettings[model.SettingRemoteControl] = "true"
	h.page.applyRemoteStatus(h.env, protocol.RemoteStatus{
		Enabled: true, Port: 9000, Code: "ABCDEFGH",
		Addresses: []string{"192.168.1.5:9000"}, Clients: 1, Protocol: 1,
	})
	snapshot := h.env.Store.Snapshot()
	if got := snapshot.Settings[string(model.SettingRemoteControl)]; got != "true" {
		t.Fatalf("remote_control snapshot = %q, want true", got)
	}
	if got := snapshot.Settings[string(model.SettingRemotePort)]; got != "9000" {
		t.Fatalf("remote_port snapshot = %q, want 9000", got)
	}
	if !h.page.remote.loaded || h.page.remote.status.Code != "ABCDEFGH" {
		t.Fatalf("remote status not kept: %+v", h.page.remote)
	}
}
