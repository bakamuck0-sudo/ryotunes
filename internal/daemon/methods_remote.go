package daemon

import (
	"context"

	"github.com/ryoku-dev/ryotunes/internal/model"
	"github.com/ryoku-dev/ryotunes/internal/protocol"
)

func init() {
	register(protocol.MethodRemoteStatus, typed(remoteStatus))
	register(protocol.MethodRemoteSetEnabled, typed(remoteSetEnabled))
	register(protocol.MethodRemoteResetPairing, typed(remoteResetPairing))
	register(protocol.MethodRemotePair, typed(remotePair))
	register(protocol.MethodRemoteAuth, typed(remoteAuth))
}

func remoteStatus(ctx context.Context, a *App, _ protocol.Null) (protocol.RemoteStatus, error) {
	if a.Remote == nil {
		return protocol.RemoteStatus{Protocol: protocol.Version, Name: hostname()}, nil
	}
	return a.Remote.Status(isRemoteOrigin(ctx)), nil
}

func remoteSetEnabled(_ context.Context, a *App, p protocol.RemoteSetEnabledParams) (protocol.RemoteStatus, error) {
	if a.Store != nil {
		value := "false"
		if p.Enabled {
			value = "true"
		}
		if err := a.Store.SetSetting(string(model.SettingRemoteControl), value); err != nil {
			return protocol.RemoteStatus{}, err
		}
	}
	if a.Remote != nil {
		if err := a.Remote.SetEnabled(p.Enabled); err != nil {
			return a.Remote.Status(false), err
		}
	}
	if a.Remote == nil {
		return protocol.RemoteStatus{Protocol: protocol.Version, Name: hostname()}, nil
	}
	return a.Remote.Status(false), nil
}

func remoteResetPairing(_ context.Context, a *App, _ protocol.Null) (protocol.RemoteStatus, error) {
	if a.Remote == nil {
		return protocol.RemoteStatus{Protocol: protocol.Version, Name: hostname()}, nil
	}
	if err := a.Remote.ResetPairing(); err != nil {
		return a.Remote.Status(false), err
	}
	return a.Remote.Status(false), nil
}

func remotePair(_ context.Context, a *App, p protocol.RemotePairParams) (protocol.RemotePairResult, error) {
	if a.Remote == nil {
		return protocol.RemotePairResult{}, coded(protocol.ErrorUnauthorized, "That pairing code isn't right.")
	}
	return a.Remote.Pair(p.Code)
}

func remoteAuth(_ context.Context, a *App, p protocol.RemoteAuthParams) (protocol.RemoteHello, error) {
	if a.Remote == nil {
		return protocol.RemoteHello{}, coded(protocol.ErrorUnauthorized, "This phone isn't paired with this computer.")
	}
	return a.Remote.Auth(p.Token)
}
