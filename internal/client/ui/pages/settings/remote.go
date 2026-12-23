package settings

import (
	"strings"

	"gioui.org/layout"

	"github.com/ryoku-dev/ryoku/docs/lithic/library/go/kit"
	"github.com/ryoku-dev/ryotunes/internal/client/state"
	"github.com/ryoku-dev/ryotunes/internal/client/ui/act"
	"github.com/ryoku-dev/ryotunes/internal/client/ui/env"
	"github.com/ryoku-dev/ryotunes/internal/model"
	"github.com/ryoku-dev/ryotunes/internal/protocol"
)

const remoteCaptionEnabled = "Control playback on this computer from Ryotunes on your iPhone. Only devices on your local network can connect."
const remoteCaptionDisabled = "Turn on Phone remote to show a pairing code for Ryotunes on your iPhone. Only devices on your local network can connect."

type remoteControls struct {
	toggle       kit.Toggle
	newCode      kit.Plaque
	status       protocol.RemoteStatus
	loaded       bool
	fetching     bool
	busy         bool
	errorMessage string
}

func (p *page) layoutRemote(gtx layout.Context, e *env.Env, snapshot state.State) layout.Dimensions {
	if !p.remote.loaded && !p.remote.fetching {
		p.fetchRemoteStatus(e)
	}
	enabled := p.valueBool(snapshot.Settings, model.SettingRemoteControl)
	rows := []layout.Widget{
		p.toggleRow(e.Th, &p.remote.toggle, enabled, false, rowSpec{
			title:   "Phone remote",
			detail:  "Allow Ryotunes on your iPhone to control playback on this computer over the local network.",
			changed: p.settingChanged(snapshot.Settings, model.SettingRemoteControl),
			reset:   func() { p.setRemoteEnabled(e, false) },
		}, func(on bool) {
			p.setRemoteEnabled(e, on)
		}),
	}
	if enabled {
		rows = append(rows, p.remoteStatusRows(e)...)
	}
	rows = append(rows, p.settingRow(e.Th, "How it works", remoteCaption(enabled), nil))
	return p.settingRows(gtx, rows...)
}

func remoteCaption(enabled bool) string {
	if enabled {
		return remoteCaptionEnabled
	}
	return remoteCaptionDisabled
}

// remoteStatusRows are the pairing details shown while Phone remote is on.
func (p *page) remoteStatusRows(e *env.Env) []layout.Widget {
	status := p.remote.status
	return []layout.Widget{
		p.settingRow(e.Th, "Pairing code", "Enter this code in Ryotunes on your iPhone to pair.", func(gtx layout.Context) layout.Dimensions {
			return kit.Text(e.Th.Theme, e.Th.T.Mono, e.Th.R.Fg, pairingCodeLabel(status.Code))(gtx)
		}),
		p.settingRow(e.Th, "Local addresses", "Phones on the same local network connect to one of these addresses.", func(gtx layout.Context) layout.Dimensions {
			return remoteAddresses(gtx, e, status.Addresses)
		}),
		p.settingRow(e.Th, "Connected phones", "Phones paired and connected to this computer right now.", func(gtx layout.Context) layout.Dimensions {
			return kit.Text(e.Th.Theme, e.Th.T.Mono, e.Th.R.Fg, pluralCount(status.Clients, "phone"))(gtx)
		}),
		p.settingRow(e.Th, "New code", "Rotate the pairing code and disconnect every connected phone.", func(gtx layout.Context) layout.Dimensions {
			p.remote.newCode.Kind, p.remote.newCode.Small, p.remote.newCode.Busy = kit.PlaqueQuiet, true, p.remote.busy
			p.remote.newCode.Label = "New code"
			if p.remote.newCode.Clicked(gtx) && !p.remote.busy {
				confirm(e, "Create a new pairing code?", "The current code stops working and every connected phone is disconnected.", "New code", func() {
					p.resetRemotePairing(e)
				})
			}
			return p.remote.newCode.Layout(gtx, e.Th.Theme)
		}),
	}
}

func remoteAddresses(gtx layout.Context, e *env.Env, addresses []string) layout.Dimensions {
	if len(addresses) == 0 {
		return kit.Label{Style: e.Th.T.Detail, Color: e.Th.R.Fg2}.Layout(gtx, e.Th.Theme, "No local network address found.")
	}
	children := make([]layout.FlexChild, 0, len(addresses))
	for _, address := range addresses {
		address := address
		children = append(children, layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			return kit.Text(e.Th.Theme, e.Th.T.Mono, e.Th.R.Fg, address)(gtx)
		}))
	}
	return layout.Flex{Axis: layout.Vertical, Alignment: layout.End}.Layout(gtx, children...)
}

// fetchRemoteStatus reads the daemon's Phone remote state, code included.
func (p *page) fetchRemoteStatus(e *env.Env) {
	if p.remote.fetching {
		return
	}
	p.remote.fetching = true
	generation := p.generation
	act.Call[protocol.RemoteStatus](e, protocol.MethodRemoteStatus, protocol.Null{}, func(status protocol.RemoteStatus, err error) {
		p.remote.fetching = false
		if generation != p.generation {
			return
		}
		p.remote.loaded = true
		if err != nil {
			p.remote.errorMessage = errorMessage(err, "Could not load phone remote status")
			toastError(e, err, "Could not load phone remote status")
			return
		}
		p.applyRemoteStatus(e, status)
	})
}

// setRemoteEnabled turns the LAN listener on or off through the remote
// method, keeping the settings snapshot in step with the daemon's answer.
func (p *page) setRemoteEnabled(e *env.Env, on bool) {
	key, value := model.SettingRemoteControl, boolString(on)
	p.pendingSettings[key] = value
	act.Call[protocol.RemoteStatus](e, protocol.MethodRemoteSetEnabled, protocol.RemoteSetEnabledParams{Enabled: on}, func(status protocol.RemoteStatus, err error) {
		if current, still := p.pendingSettings[key]; still && current == value {
			delete(p.pendingSettings, key)
		}
		if err != nil {
			toastError(e, err, "Could not update phone remote")
			return
		}
		p.applyRemoteStatus(e, status)
	})
}

// resetRemotePairing rotates the code and token and disconnects every phone.
func (p *page) resetRemotePairing(e *env.Env) {
	if p.remote.busy {
		return
	}
	p.remote.busy = true
	act.Call[protocol.RemoteStatus](e, protocol.MethodRemoteResetPairing, protocol.Null{}, func(status protocol.RemoteStatus, err error) {
		p.remote.busy = false
		if err != nil {
			toastError(e, err, "Could not create a new pairing code")
			return
		}
		p.applyRemoteStatus(e, status)
		if e.Toast != nil {
			e.Toast("New pairing code created. Connected phones were disconnected.", env.ToastSuccess)
		}
	})
}

func (p *page) applyRemoteStatus(e *env.Env, status protocol.RemoteStatus) {
	p.remote.status = status
	p.remote.loaded = true
	p.remote.errorMessage = ""
	if e.Store == nil {
		return
	}
	e.Store.SetSetting(string(model.SettingRemoteControl), boolString(status.Enabled))
	if status.Port > 0 {
		e.Store.SetSetting(string(model.SettingRemotePort), intString(status.Port))
	}
}

// formatPairingCode normalizes a pairing code and groups its eight
// characters as XXXX-XXXX.
func formatPairingCode(code string) string {
	cleaned := strings.Map(func(r rune) rune {
		switch r {
		case ' ', '-', '\t', '\n', '\r':
			return -1
		}
		return r
	}, strings.ToUpper(strings.TrimSpace(code)))
	if len(cleaned) == 8 {
		return cleaned[:4] + "-" + cleaned[4:]
	}
	return cleaned
}

func pairingCodeLabel(code string) string {
	if formatted := formatPairingCode(code); formatted != "" {
		return formatted
	}
	return "—"
}
