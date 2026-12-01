import 'dart:async';
import 'package:flutter_webrtc/flutter_webrtc.dart';

enum CallStatus { idle, calling, incoming, connected }

class CallSnapshot {
  final CallStatus status;
  final String? peerId;
  final String? peerName;
  final Map<String, dynamic>? pendingOffer;
  final bool video;
  final bool muted;
  final bool speakerOn;
  final int seconds;

  const CallSnapshot({
    this.status = CallStatus.idle,
    this.peerId,
    this.peerName,
    this.pendingOffer,
    this.video = false,
    this.muted = false,
    this.speakerOn = false,
    this.seconds = 0,
  });

  CallSnapshot copyWith({
    CallStatus? status,
    String? peerId,
    String? peerName,
    Map<String, dynamic>? pendingOffer,
    bool? video,
    bool? muted,
    bool? speakerOn,
    int? seconds,
  }) {
    return CallSnapshot(
      status: status ?? this.status,
      peerId: peerId ?? this.peerId,
      peerName: peerName ?? this.peerName,
      pendingOffer: pendingOffer ?? this.pendingOffer,
      video: video ?? this.video,
      muted: muted ?? this.muted,
      speakerOn: speakerOn ?? this.speakerOn,
      seconds: seconds ?? this.seconds,
    );
  }
}

class WebRtcService {
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  Timer? _timer;
  CallSnapshot _state = const CallSnapshot();
  final _controller = StreamController<CallSnapshot>.broadcast();

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  bool _renderersInitialized = false;

  Stream<CallSnapshot> get stream => _controller.stream;
  CallSnapshot get current => _state;

  Future<void> _ensureRenderers() async {
    if (_renderersInitialized) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _renderersInitialized = true;
  }

  void _emit(CallSnapshot next) {
    _state = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  Future<RTCPeerConnection> _createPc(
    String peerId,
    bool video,
    void Function(String type, Map<String, dynamic> payload) sendSignal,
  ) async {
    if (video) await _ensureRenderers();

    final pc = await createPeerConnection({
      'iceServers': <Map<String, dynamic>>[],
    });
    _pc = pc;

    final stream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': video
          ? {'facingMode': 'user', 'width': 640, 'height': 480}
          : false,
    });
    _localStream = stream;
    if (video) {
      localRenderer.srcObject = stream;
    }

    for (final track in stream.getTracks()) {
      await pc.addTrack(track, stream);
    }

    pc.onTrack = (event) {
      if (event.streams.isNotEmpty && video) {
        remoteRenderer.srcObject = event.streams.first;
      }
    };

    pc.onIceCandidate = (candidate) {
      if (candidate.candidate != null) {
        sendSignal('webrtc:ice', {
          'targetId': peerId,
          'candidate': {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          },
        });
      }
    };

    pc.onConnectionState = (state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateClosed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        cleanup();
      }
    };

    return pc;
  }

  Future<void> startCall(
    String peerId,
    String peerName,
    void Function(String type, Map<String, dynamic> payload) sendSignal, {
    bool video = false,
  }) async {
    await cleanup();
    _emit(CallSnapshot(
      status: CallStatus.calling,
      peerId: peerId,
      peerName: peerName,
      video: video,
    ));
    try {
      final pc = await _createPc(peerId, video, sendSignal);
      final offer = await pc.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': video,
      });
      await pc.setLocalDescription(offer);
      sendSignal('webrtc:offer', {
        'targetId': peerId,
        'video': video,
        'offer': {'sdp': offer.sdp, 'type': offer.type},
      });
    } catch (_) {
      await cleanup();
    }
  }

  void receiveIncomingOffer(
    String peerId,
    String peerName,
    Map<String, dynamic> offer, {
    bool video = false,
  }) {
    if (_state.status != CallStatus.idle) return;
    _emit(CallSnapshot(
      status: CallStatus.incoming,
      peerId: peerId,
      peerName: peerName,
      pendingOffer: offer,
      video: video,
    ));
  }

  Future<void> acceptIncomingCall(
    void Function(String type, Map<String, dynamic> payload) sendSignal,
  ) async {
    final peerId = _state.peerId;
    final offer = _state.pendingOffer;
    final video = _state.video;
    if (peerId == null || offer == null) return;

    try {
      final pc = await _createPc(peerId, video, sendSignal);
      await pc.setRemoteDescription(
        RTCSessionDescription(offer['sdp'] as String?, offer['type'] as String?),
      );
      final answer = await pc.createAnswer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': video,
      });
      await pc.setLocalDescription(answer);
      sendSignal('webrtc:answer', {
        'targetId': peerId,
        'answer': {'sdp': answer.sdp, 'type': answer.type},
      });
      _startCallTimer();
      _emit(_state.copyWith(status: CallStatus.connected, pendingOffer: null));
    } catch (_) {
      await cleanup();
    }
  }

  Future<void> handleAnswer(Map<String, dynamic> answer) async {
    if (_pc == null) return;
    await _pc!.setRemoteDescription(
      RTCSessionDescription(answer['sdp'] as String?, answer['type'] as String?),
    );
    _startCallTimer();
    _emit(_state.copyWith(status: CallStatus.connected));
  }

  Future<void> handleIceCandidate(Map<String, dynamic> candidate) async {
    if (_pc == null) return;
    try {
      await _pc!.addCandidate(
        RTCIceCandidate(
          candidate['candidate'] as String?,
          candidate['sdpMid'] as String?,
          (candidate['sdpMLineIndex'] as num?)?.toInt(),
        ),
      );
    } catch (_) {}
  }

  void _startCallTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_state.status == CallStatus.connected) {
        _emit(_state.copyWith(seconds: _state.seconds + 1));
      }
    });
  }

  void toggleMute() {
    final nextMuted = !_state.muted;
    for (final track in _localStream?.getAudioTracks() ?? []) {
      track.enabled = !nextMuted;
    }
    _emit(_state.copyWith(muted: nextMuted));
  }

  Future<void> toggleSpeaker() async {
    final next = !_state.speakerOn;
    await Helper.setSpeakerphoneOn(next);
    _emit(_state.copyWith(speakerOn: next));
  }

  Future<void> switchCamera() async {
    final videoTracks = _localStream?.getVideoTracks() ?? [];
    if (videoTracks.isNotEmpty) {
      await Helper.switchCamera(videoTracks.first);
    }
  }

  Future<void> endCall(void Function(String type, Map<String, dynamic> payload) sendSignal) async {
    final peerId = _state.peerId;
    if (peerId != null) {
      sendSignal('webrtc:end', {'targetId': peerId});
    }
    await cleanup();
  }

  Future<void> cleanup() async {
    _timer?.cancel();
    _timer = null;
    if (_renderersInitialized) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
    }
    try {
      for (final t in _localStream?.getTracks() ?? []) {
        await t.stop();
      }
      await _localStream?.dispose();
    } catch (_) {}
    _localStream = null;
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    _emit(const CallSnapshot());
  }

  void dispose() {
    cleanup();
    if (_renderersInitialized) {
      localRenderer.dispose();
      remoteRenderer.dispose();
    }
    _controller.close();
  }
}
