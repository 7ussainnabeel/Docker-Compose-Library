import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  Archive,
  ArrowLeft,
  Calendar,
  Check,
  Contact,
  Copy,
  Eye,
  EyeOff,
  FileText,
  Forward,
  Image as ImageIcon,
  Lock,
  MapPin,
  MessageSquare,
  Mic,
  MicOff,
  Moon,
  MoreVertical,
  Paperclip,
  Phone,
  PhoneCall,
  PhoneOff,
  Plus,
  Radio,
  Reply,
  Search,
  Send,
  Settings,
  Smile,
  Square,
  Star,
  Sun,
  Trash2,
  Users,
  Video,
  Vote,
  Wifi,
} from 'lucide-react';
import { decryptBytes, decryptText, encryptBytes, encryptText, isCryptoAvailable } from './utils/crypto.js';
import {
  deleteMessageById,
  getAllGroups,
  getAllMessages,
  getVoiceNoteBlob,
  saveGroup,
  saveMessage,
  saveVoiceNoteBlob,
} from './utils/db.js';
import { LanWsClient, resolveHttpBaseUrl } from './utils/wsClient.js';

const STORAGE_PROFILE_KEY = 'lan_messenger_profile_v1';
const STORAGE_THEME_KEY = 'lan_messenger_theme_v1';

function getInitialProfile() {
  try {
    const raw = localStorage.getItem(STORAGE_PROFILE_KEY);
    if (raw) return JSON.parse(raw);
  } catch {
    // ignore
  }
  return {
    id: crypto.randomUUID(),
    username: '',
    avatar: '',
    sharedKey: 'lan-secret-key',
    serverUrl: '',
    onboarded: false,
  };
}

const STICKER_PACK = ['🎉', '❤️', '😂', '🔥', '👍', '🥳', '🚀', '😎', '🙏', '💯', '🤩', '🫶'];

function parseRichPayload(text) {
  if (typeof text === 'string' && text.startsWith('{"__lmType":')) {
    try {
      return JSON.parse(text);
    } catch {
      return null;
    }
  }
  return null;
}

function formatBytes(bytes) {
  if (!bytes) return '0 B';
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function formatMessagePreview(msg) {
  if (!msg) return '';
  if (msg.kind === 'voice') return '🎤 Voice message';
  const rich = parseRichPayload(msg.text);
  if (rich) {
    switch (rich.__lmType) {
      case 'photo':
        return '📷 Photo';
      case 'document':
        return `📄 ${rich.name || 'Document'}`;
      case 'location':
        return `📍 ${rich.label || 'Location'}`;
      case 'poll':
        return `📊 ${rich.question || 'Poll'}`;
      case 'contact':
        return `👤 ${rich.name || 'Contact'}`;
      case 'event':
        return `📅 ${rich.title || 'Event'}`;
      case 'sticker':
        return `${rich.emoji || '😊'}`;
      case 'reply':
        return rich.text || '';
      default:
        return msg.text;
    }
  }
  return msg.text;
}

function formatTime(ts) {
  if (!ts) return '';
  return new Date(ts).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
}

function AvatarContent({ avatar, name }) {
  if (avatar && avatar.startsWith('data:image/')) {
    return <img src={avatar} alt={name || 'Avatar'} />;
  }
  return <>{(avatar || name || '?').slice(0, 2).toUpperCase()}</>;
}

function compressProfileImage(file) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => {
      const img = new Image();
      img.onload = () => {
        const size = 160;
        const canvas = document.createElement('canvas');
        canvas.width = size;
        canvas.height = size;
        const ctx = canvas.getContext('2d');
        const minSide = Math.min(img.width, img.height);
        const sx = (img.width - minSide) / 2;
        const sy = (img.height - minSide) / 2;
        ctx.drawImage(img, sx, sy, minSide, minSide, 0, 0, size, size);
        resolve(canvas.toDataURL('image/jpeg', 0.72));
      };
      img.onerror = reject;
      img.src = reader.result;
    };
    reader.onerror = reject;
    reader.readAsDataURL(file);
  });
}

function VoicePlayer({ noteId, durationMs }) {
  const [url, setUrl] = useState(null);

  useEffect(() => {
    let active = true;
    let objectUrl = null;
    getVoiceNoteBlob(noteId).then((rec) => {
      if (active && rec?.blob) {
        objectUrl = URL.createObjectURL(rec.blob);
        setUrl(objectUrl);
      }
    });
    return () => {
      active = false;
      if (objectUrl) URL.revokeObjectURL(objectUrl);
    };
  }, [noteId]);

  const secs = Math.max(1, Math.round((durationMs || 0) / 1000));
  return (
    <div className="voice-note-box">
      <div style={{ fontSize: 12, fontWeight: 600 }}>Voice Note ({secs}s)</div>
      {url ? <audio controls src={url} /> : <span style={{ fontSize: 12 }}>Loading audio...</span>}
    </div>
  );
}

export default function App() {
  const [theme, setTheme] = useState(() => localStorage.getItem(STORAGE_THEME_KEY) || 'light');
  const [profile, setProfile] = useState(getInitialProfile);
  const [showOnboarding, setShowOnboarding] = useState(() => !getInitialProfile().onboarded);
  const [showSharedKey, setShowSharedKey] = useState(false);
  const [copiedId, setCopiedId] = useState(false);

  const [wsStatus, setWsStatus] = useState('disconnected');
  const [users, setUsers] = useState([]);
  const [groups, setGroups] = useState([]);
  const [messages, setMessages] = useState([]);
  const [activeChat, setActiveChat] = useState(null); // { type: 'direct' | 'group', id: string }
  const [unreadMap, setUnreadMap] = useState({});
  const [typingMap, setTypingMap] = useState({});
  const [search, setSearch] = useState('');
  const [chatFilter, setChatFilter] = useState('all'); // 'all' | 'unread' | 'groups'
  const [draft, setDraft] = useState('');

  // Group modal
  const [showGroupModal, setShowGroupModal] = useState(false);
  const [groupName, setGroupName] = useState('');
  const [selectedMembers, setSelectedMembers] = useState([]);
  const [sidebarTab, setSidebarTab] = useState('chats');
  const [settingsSection, setSettingsSection] = useState('menu');
  const [wallpaper, setWallpaper] = useState(() => localStorage.getItem('lm_web_wallpaper') || 'default');
  const [privacy, setPrivacy] = useState(() => {
    const defaults = {
      readReceipts: true,
      showOnline: true,
      showTyping: true,
      hidePreviews: false,
      disappearing: 'Off',
    };
    try {
      return { ...defaults, ...JSON.parse(localStorage.getItem('lm_web_privacy') || '{}') };
    } catch {
      return defaults;
    }
  });
  const [showNewChatModal, setShowNewChatModal] = useState(false);
  const [showGroupInfo, setShowGroupInfo] = useState(false);
  const [cropModal, setCropModal] = useState(null); // { src, circular, aspectRatio, onDone }
  const [cropZoom, setCropZoom] = useState(1);
  const [cropOffset, setCropOffset] = useState({ x: 0, y: 0 });
  const cropImgRef = useRef(null);
  const cropDragRef = useRef(null);
  const [showArchived, setShowArchived] = useState(false);
  const [archivedChats, setArchivedChats] = useState(() => {
    try {
      return JSON.parse(localStorage.getItem('lm_archived_chats') || '[]');
    } catch {
      return [];
    }
  });
  const [chatContextMenu, setChatContextMenu] = useState(null);

  // Discovery modal
  const [showDiscovery, setShowDiscovery] = useState(false);
  const [discoveryData, setDiscoveryData] = useState(null);

  // Push-to-talk recording
  const [isRecording, setIsRecording] = useState(false);
  const mediaRecorderRef = useRef(null);
  const recordedChunksRef = useRef([]);
  const recordStartRef = useRef(0);
  const voiceAssemblerRef = useRef(new Map());

  // WebRTC Voice / Video Call state
  const [callState, setCallState] = useState(null); // { peerId, status: 'calling'|'incoming'|'connected', offer?, muted, video }
  const [callSeconds, setCallSeconds] = useState(0);
  const pcRef = useRef(null);
  const localStreamRef = useRef(null);
  const remoteStreamRef = useRef(null);
  const remoteAudioRef = useRef(null);
  const localVideoRef = useRef(null);
  const remoteVideoRef = useRef(null);

  // Rich attachments, stickers, polls, events, contacts
  const [showAttachMenu, setShowAttachMenu] = useState(false);
  const [showStickerTray, setShowStickerTray] = useState(false);
  const [richModal, setRichModal] = useState(null); // 'poll' | 'contact' | 'event' | null
  const [pollQuestion, setPollQuestion] = useState('');
  const [pollOptions, setPollOptions] = useState('Yes, No');
  const [contactName, setContactName] = useState('');
  const [contactPhone, setContactPhone] = useState('');
  const [eventTitle, setEventTitle] = useState('');
  const [eventWhen, setEventWhen] = useState('');
  const [eventWhere, setEventWhere] = useState('');
  const [pollVotes, setPollVotes] = useState({}); // { [pollId]: { [senderId]: optionIdx } }
  const [contextMenu, setContextMenu] = useState(null); // { x, y, msg, rich, isOut }
  const [replyingTo, setReplyingTo] = useState(null);
  const [forwardingMsg, setForwardingMsg] = useState(null);
  const [starredIds, setStarredIds] = useState({});

  const wsClientRef = useRef(null);
  const messagesEndRef = useRef(null);
  const typingTimerRef = useRef(null);
  const profileRef = useRef(profile);
  profileRef.current = profile;

  useEffect(() => {
    document.documentElement.setAttribute('data-theme', theme);
    localStorage.setItem(STORAGE_THEME_KEY, theme);
  }, [theme]);

  // Load local IndexedDB history on mount
  useEffect(() => {
    getAllMessages().then(setMessages).catch(console.error);
    getAllGroups().then(setGroups).catch(console.error);
  }, []);

  // Auto-scroll chat
  useEffect(() => {
    messagesEndRef.current?.scrollIntoView({ behavior: 'smooth' });
  }, [messages, activeChat]);

  // Call duration timer & attach video streams after overlay mounts
  useEffect(() => {
    if (callState?.video) {
      if (localVideoRef.current && localStreamRef.current) {
        localVideoRef.current.srcObject = localStreamRef.current;
        localVideoRef.current.play?.().catch(() => {});
      }
      if (remoteVideoRef.current && remoteStreamRef.current) {
        remoteVideoRef.current.srcObject = remoteStreamRef.current;
        remoteVideoRef.current.play?.().catch(() => {});
      }
    }
    if (callState?.status !== 'connected') {
      setCallSeconds(0);
      return;
    }
    const id = setInterval(() => setCallSeconds((s) => s + 1), 1000);
    return () => clearInterval(id);
  }, [callState?.status, callState?.video]);

  // Connect WebSocket once onboarded
  useEffect(() => {
    if (!profile.onboarded || !profile.username) return;
    const client = new LanWsClient();
    wsClientRef.current = client;

    const unsubStatus = client.onStatus(setWsStatus);
    const unsubMsg = client.onMessage(async ({ type, payload }) => {
      const me = profileRef.current;

      if (type === 'registered') {
        if (Array.isArray(payload.groups)) {
          setGroups(payload.groups);
          for (const g of payload.groups) saveGroup(g).catch(() => { });
        }
      } else if (type === 'presence:list') {
        setUsers((payload.users || []).filter((u) => u.id !== me.id));
      } else if (type === 'group:created' || type === 'group:updated') {
        if (payload.group) {
          await saveGroup(payload.group);
          setGroups((prev) => {
            const exists = prev.some((g) => g.id === payload.group.id);
            if (exists) {
              return prev.map((g) => (g.id === payload.group.id ? payload.group : g));
            }
            return [payload.group, ...prev];
          });
        }
      } else if (type === 'group:deleted') {
        const gid = payload.groupId;
        if (gid) {
          setGroups((prev) => prev.filter((g) => g.id !== gid));
          setActiveChat((cur) => (cur?.type === 'group' && cur.id === gid ? null : cur));
          setShowGroupInfo(false);
        }
      } else if (type === 'typing') {
        const key = payload.groupId || payload.senderId;
        setTypingMap((prev) => ({ ...prev, [key]: payload.isTyping ? payload.senderId : null }));
      } else if (type === 'chat:message') {
        const chatId = payload.groupId ? `group:${payload.groupId}` : `direct:${payload.senderId}`;
        let text = '[Unable to decrypt - check shared key]';
        try {
          text = await decryptText(payload.ciphertext, payload.iv, payload.salt, me.sharedKey);
        } catch {
          // keep fallback notice
        }
        const rich = parseRichPayload(text);
        if (rich?.__lmType === 'delete_msg') {
          await deleteMessageById(rich.targetMsgId);
          setMessages((prev) => prev.filter((m) => m.msgId !== rich.targetMsgId));
          return;
        }
        if (rich?.__lmType === 'poll_vote') {
          setPollVotes((prev) => ({
            ...prev,
            [rich.pollId]: { ...(prev[rich.pollId] || {}), [payload.senderId]: rich.optionIndex },
          }));
          return;
        }
        const record = {
          msgId: payload.msgId,
          chatId,
          senderId: payload.senderId,
          recipientId: payload.recipientId,
          groupId: payload.groupId,
          kind: 'text',
          text,
          timestamp: payload.timestamp || Date.now(),
        };
        await saveMessage(record);
        setMessages((prev) => (prev.some((m) => m.msgId === record.msgId) ? prev : [...prev, record]));
        setUnreadMap((prev) => ({ ...prev, [chatId]: (prev[chatId] || 0) + 1 }));
      } else if (type === 'voice:chunk') {
        let entry = voiceAssemblerRef.current.get(payload.noteId);
        if (!entry) {
          entry = {
            chunks: new Array(payload.totalChunks),
            received: 0,
            meta: payload,
          };
          voiceAssemblerRef.current.set(payload.noteId, entry);
        }
        try {
          const plain = await decryptBytes(
            payload.ciphertext,
            payload.iv,
            payload.salt,
            me.sharedKey
          );
          entry.chunks[payload.seq] = plain;
          entry.received += 1;
        } catch {
          // decryption failed
        }
      } else if (type === 'voice:end') {
        const entry = voiceAssemblerRef.current.get(payload.noteId);
        if (entry && entry.chunks.every(Boolean)) {
          const blob = new Blob(entry.chunks, { type: payload.mimeType || 'audio/webm' });
          await saveVoiceNoteBlob(payload.noteId, blob, payload.mimeType);
          voiceAssemblerRef.current.delete(payload.noteId);

          const chatId = payload.groupId ? `group:${payload.groupId}` : `direct:${payload.senderId}`;
          const record = {
            msgId: payload.noteId,
            chatId,
            senderId: payload.senderId,
            recipientId: payload.recipientId,
            groupId: payload.groupId,
            kind: 'voice',
            durationMs: payload.durationMs || 0,
            timestamp: payload.timestamp || Date.now(),
          };
          await saveMessage(record);
          setMessages((prev) => (prev.some((m) => m.msgId === record.msgId) ? prev : [...prev, record]));
          setUnreadMap((prev) => ({ ...prev, [chatId]: (prev[chatId] || 0) + 1 }));
        }
      } else if (type === 'webrtc:offer') {
        setCallState({
          peerId: payload.senderId,
          status: 'incoming',
          offer: payload.offer,
          video: Boolean(payload.video),
          muted: false,
        });
      } else if (type === 'webrtc:answer') {
        if (pcRef.current && payload.answer) {
          await pcRef.current.setRemoteDescription(new RTCSessionDescription(payload.answer));
          setCallState((prev) => (prev ? { ...prev, status: 'connected' } : null));
        }
      } else if (type === 'webrtc:ice') {
        if (pcRef.current && payload.candidate) {
          try {
            await pcRef.current.addIceCandidate(new RTCIceCandidate(payload.candidate));
          } catch {
            // ignore stale ICE candidates
          }
        }
      } else if (type === 'webrtc:end') {
        cleanupCall();
      }
    });

    client.connect(profile.serverUrl, {
      id: profile.id,
      username: profile.username,
      avatar: profile.avatar,
    });

    return () => {
      unsubStatus();
      unsubMsg();
      client.disconnect();
    };
  }, [profile.onboarded, profile.id, profile.username, profile.avatar, profile.serverUrl]);

  // Clear unread when switching chat
  useEffect(() => {
    if (!activeChat) return;
    const key = `${activeChat.type}:${activeChat.id}`;
    setUnreadMap((prev) => {
      if (!prev[key]) return prev;
      const copy = { ...prev };
      delete copy[key];
      return copy;
    });
  }, [activeChat, messages.length]);

  function cleanupCall() {
    if (pcRef.current) {
      pcRef.current.close();
      pcRef.current = null;
    }
    if (localStreamRef.current) {
      localStreamRef.current.getTracks().forEach((t) => t.stop());
      localStreamRef.current = null;
    }
    remoteStreamRef.current = null;
    setCallState(null);
  }

  async function createPeerConnection(peerId, video = false) {
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      throw new Error(
        'Camera/microphone requires HTTPS or localhost in this browser.'
      );
    }
    // Pure LAN WebRTC (no STUN/TURN needed on local WiFi/LAN)
    const pc = new RTCPeerConnection({ iceServers: [] });
    pcRef.current = pc;

    const stream = await navigator.mediaDevices.getUserMedia({ audio: true, video });
    localStreamRef.current = stream;
    if (video && localVideoRef.current) {
      localVideoRef.current.srcObject = stream;
      localVideoRef.current.play?.().catch(() => {});
    }
    stream.getTracks().forEach((track) => pc.addTrack(track, stream));

    pc.ontrack = (event) => {
      const remoteStream = event.streams[0] || new MediaStream([event.track]);
      remoteStreamRef.current = remoteStream;
      if (remoteAudioRef.current) {
        remoteAudioRef.current.srcObject = remoteStream;
        remoteAudioRef.current.play?.().catch(() => {});
      }
      if (remoteVideoRef.current) {
        remoteVideoRef.current.srcObject = remoteStream;
        remoteVideoRef.current.play?.().catch(() => {});
      }
    };

    pc.onicecandidate = (event) => {
      if (event.candidate) {
        wsClientRef.current?.send('webrtc:ice', {
          targetId: peerId,
          candidate: event.candidate,
        });
      }
    };

    pc.onconnectionstatechange = () => {
      if (['failed', 'disconnected', 'closed'].includes(pc.connectionState)) {
        cleanupCall();
      }
    };

    return pc;
  }

  async function startVoiceCall(peerId, video = false) {
    try {
      setCallState({ peerId, status: 'calling', video, muted: false });
      const pc = await createPeerConnection(peerId, video);
      const offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      wsClientRef.current?.send('webrtc:offer', { targetId: peerId, offer, video });
    } catch (err) {
      alert(`Unable to start ${video ? 'video' : 'voice'} call: ${err.message}`);
      cleanupCall();
    }
  }

  async function acceptVoiceCall() {
    if (!callState?.offer) return;
    try {
      const pc = await createPeerConnection(callState.peerId, Boolean(callState.video));
      await pc.setRemoteDescription(new RTCSessionDescription(callState.offer));
      const answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      wsClientRef.current?.send('webrtc:answer', {
        targetId: callState.peerId,
        answer,
      });
      setCallState((prev) => (prev ? { ...prev, status: 'connected', offer: null } : null));
    } catch (err) {
      alert(`Unable to accept call: ${err.message}`);
      cleanupCall();
    }
  }

  function endVoiceCall() {
    if (callState?.peerId) {
      wsClientRef.current?.send('webrtc:end', { targetId: callState.peerId });
    }
    cleanupCall();
  }

  function toggleMute() {
    if (!localStreamRef.current) return;
    const nextMuted = !callState?.muted;
    localStreamRef.current.getAudioTracks().forEach((t) => {
      t.enabled = !nextMuted;
    });
    setCallState((prev) => (prev ? { ...prev, muted: nextMuted } : null));
  }

  function saveOnboarding(e) {
    e.preventDefault();
    if (!profile.username.trim() || !profile.sharedKey.trim()) return;
    const next = {
      ...profile,
      username: profile.username.trim(),
      sharedKey: profile.sharedKey,
      serverUrl: profile.serverUrl.trim(),
      onboarded: true,
    };
    localStorage.setItem(STORAGE_PROFILE_KEY, JSON.stringify(next));
    setProfile(next);
    setShowOnboarding(false);
  }

  function copyUuid() {
    navigator.clipboard?.writeText(profile.id);
    setCopiedId(true);
    setTimeout(() => setCopiedId(false), 1500);
  }

  async function sendEncryptedContent(text, { saveLocally = true } = {}) {
    if (!activeChat) return;
    try {
      const encrypted = await encryptText(text, profile.sharedKey);
      const msgId = crypto.randomUUID();
      const timestamp = Date.now();
      const chatId = `${activeChat.type}:${activeChat.id}`;

      const payload = {
        msgId,
        recipientId: activeChat.type === 'direct' ? activeChat.id : null,
        groupId: activeChat.type === 'group' ? activeChat.id : null,
        ...encrypted,
        timestamp,
      };

      wsClientRef.current?.send('chat:message', payload);

      if (saveLocally) {
        const localRecord = {
          msgId,
          chatId,
          senderId: profile.id,
          recipientId: payload.recipientId,
          groupId: payload.groupId,
          kind: 'text',
          text,
          timestamp,
        };
        await saveMessage(localRecord);
        setMessages((prev) => [...prev, localRecord]);
      }
    } catch (err) {
      alert(err.message);
    }
  }

  useEffect(() => {
    if (!contextMenu) return;
    const close = () => setContextMenu(null);
    window.addEventListener('click', close);
    return () => window.removeEventListener('click', close);
  }, [contextMenu]);

  async function handleSendText(e) {
    e.preventDefault();
    if (!draft.trim() || !activeChat) return;
    const text = draft.trim();
    setDraft('');
    sendTyping(false);
    if (replyingTo) {
      const quoted = replyingTo.kind === 'voice'
        ? '🎤 Voice message'
        : formatMessagePreview(replyingTo);
      setReplyingTo(null);
      await sendEncryptedContent(JSON.stringify({ __lmType: 'reply', replyText: quoted, text }));
      return;
    }
    await sendEncryptedContent(text);
  }

  function extractCopyText(m, rich) {
    if (rich?.__lmType === 'reply') return rich.text || '';
    if (rich?.__lmType === 'location') return `${rich.lat}, ${rich.lng}`;
    if (rich?.__lmType === 'contact') return `${rich.name} (${rich.phone})`;
    if (rich?.__lmType === 'event') return `${rich.title} • ${rich.when}`;
    if (rich?.__lmType === 'poll') return rich.question || '';
    if (rich?.__lmType === 'sticker') return rich.emoji || '';
    return m.text;
  }

  async function handleSendPhoto(e) {
    const file = e.target.files?.[0];
    setShowAttachMenu(false);
    if (!file) return;
    const reader = new FileReader();
    reader.onload = async () => {
      const img = new Image();
      img.onload = async () => {
        const maxSide = 900;
        const scale = Math.min(1, maxSide / Math.max(img.width, img.height));
        const canvas = document.createElement('canvas');
        canvas.width = Math.round(img.width * scale);
        canvas.height = Math.round(img.height * scale);
        canvas.getContext('2d').drawImage(img, 0, 0, canvas.width, canvas.height);
        const dataUrl = canvas.toDataURL('image/jpeg', 0.78);
        await sendEncryptedContent(
          JSON.stringify({ __lmType: 'photo', dataUrl, name: file.name })
        );
      };
      img.src = reader.result;
    };
    reader.readAsDataURL(file);
  }

  async function handleSendDocument(e) {
    const file = e.target.files?.[0];
    setShowAttachMenu(false);
    if (!file) return;
    if (file.size > 6 * 1024 * 1024) {
      alert('Please choose a document smaller than 6 MB.');
      return;
    }
    const reader = new FileReader();
    reader.onload = async () => {
      await sendEncryptedContent(
        JSON.stringify({
          __lmType: 'document',
          name: file.name,
          size: file.size,
          mimeType: file.type || 'application/octet-stream',
          dataUrl: reader.result,
        })
      );
    };
    reader.readAsDataURL(file);
  }

  function handleSendLocation() {
    setShowAttachMenu(false);
    if (!navigator.geolocation) {
      alert('Geolocation is not supported in this browser.');
      return;
    }
    navigator.geolocation.getCurrentPosition(
      async (pos) => {
        await sendEncryptedContent(
          JSON.stringify({
            __lmType: 'location',
            lat: pos.coords.latitude,
            lng: pos.coords.longitude,
            label: 'Shared Location',
          })
        );
      },
      (err) => alert(`Location error: ${err.message}`)
    );
  }

  async function voteOnPoll(pollId, optionIndex) {
    setPollVotes((prev) => ({
      ...prev,
      [pollId]: { ...(prev[pollId] || {}), [profile.id]: optionIndex },
    }));
    await sendEncryptedContent(
      JSON.stringify({ __lmType: 'poll_vote', pollId, optionIndex }),
      { saveLocally: false }
    );
  }

  function sendTyping(isTyping) {
    if (!activeChat || !privacy.showTyping) return;
    wsClientRef.current?.send('typing', {
      recipientId: activeChat.type === 'direct' ? activeChat.id : null,
      groupId: activeChat.type === 'group' ? activeChat.id : null,
      isTyping,
    });
  }

  function handleDraftChange(val) {
    setDraft(val);
    sendTyping(true);
    clearTimeout(typingTimerRef.current);
    typingTimerRef.current = setTimeout(() => sendTyping(false), 1200);
  }

  async function togglePushToTalk() {
    if (!activeChat) return;
    if (isRecording && mediaRecorderRef.current) {
      mediaRecorderRef.current.stop();
      setIsRecording(false);
      return;
    }

    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
      const recorder = new MediaRecorder(stream);
      recordedChunksRef.current = [];
      recordStartRef.current = Date.now();
      mediaRecorderRef.current = recorder;

      recorder.ondataavailable = (ev) => {
        if (ev.data && ev.data.size > 0) recordedChunksRef.current.push(ev.data);
      };

      recorder.onstop = async () => {
        stream.getTracks().forEach((t) => t.stop());
        const durationMs = Date.now() - recordStartRef.current;
        const mimeType = recorder.mimeType || 'audio/webm';
        const fullBlob = new Blob(recordedChunksRef.current, { type: mimeType });
        const buffer = new Uint8Array(await fullBlob.arrayBuffer());

        const noteId = crypto.randomUUID();
        const CHUNK_SIZE = 32 * 1024;
        const totalChunks = Math.max(1, Math.ceil(buffer.byteLength / CHUNK_SIZE));

        for (let seq = 0; seq < totalChunks; seq += 1) {
          const slice = buffer.slice(seq * CHUNK_SIZE, (seq + 1) * CHUNK_SIZE);
          const encrypted = await encryptBytes(slice, profile.sharedKey);
          wsClientRef.current?.send('voice:chunk', {
            noteId,
            recipientId: activeChat.type === 'direct' ? activeChat.id : null,
            groupId: activeChat.type === 'group' ? activeChat.id : null,
            seq,
            totalChunks,
            mimeType,
            ...encrypted,
          });
        }

        const timestamp = Date.now();
        wsClientRef.current?.send('voice:end', {
          noteId,
          recipientId: activeChat.type === 'direct' ? activeChat.id : null,
          groupId: activeChat.type === 'group' ? activeChat.id : null,
          totalChunks,
          durationMs,
          mimeType,
          timestamp,
        });

        await saveVoiceNoteBlob(noteId, fullBlob, mimeType);
        const chatId = `${activeChat.type}:${activeChat.id}`;
        const localRecord = {
          msgId: noteId,
          chatId,
          senderId: profile.id,
          recipientId: activeChat.type === 'direct' ? activeChat.id : null,
          groupId: activeChat.type === 'group' ? activeChat.id : null,
          kind: 'voice',
          durationMs,
          timestamp,
        };
        await saveMessage(localRecord);
        setMessages((prev) => [...prev, localRecord]);
      };

      recorder.start();
      setIsRecording(true);
    } catch (err) {
      alert(`Microphone unavailable: ${err.message}`);
    }
  }

  function handleCreateGroup(e) {
    e.preventDefault();
    if (!groupName.trim()) return;
    wsClientRef.current?.send('group:create', {
      name: groupName.trim(),
      memberIds: selectedMembers,
    });
    setGroupName('');
    setSelectedMembers([]);
    setShowGroupModal(false);
  }

  async function openDiscoveryModal() {
    setShowDiscovery(true);
    try {
      const res = await fetch(`${resolveHttpBaseUrl(profile.serverUrl)}/api/discovery`);
      if (res.ok) setDiscoveryData(await res.json());
    } catch {
      setDiscoveryData(null);
    }
  }

  const userMap = useMemo(() => {
    const m = new Map();
    for (const u of users) m.set(u.id, u);
    return m;
  }, [users]);

  const activeMessages = useMemo(() => {
    if (!activeChat) return [];
    const key = `${activeChat.type}:${activeChat.id}`;
    return messages.filter((m) => m.chatId === key);
  }, [messages, activeChat]);

  function openImageCropper(file, { circular = false, aspectRatio = 1, onDone }) {
    const reader = new FileReader();
    reader.onload = () => {
      if (typeof reader.result === 'string') {
        setCropZoom(1);
        setCropOffset({ x: 0, y: 0 });
        setCropModal({ src: reader.result, circular, aspectRatio, onDone });
      }
    };
    reader.readAsDataURL(file);
  }

  function applyCrop() {
    if (!cropModal || !cropImgRef.current) return;
    const img = cropImgRef.current;
    const nw = img.naturalWidth || 1;
    const nh = img.naturalHeight || 1;
    const frameW = 240;
    const frameH = Math.round(frameW / (cropModal.aspectRatio || 1));
    const baseScale = Math.max(frameW / nw, frameH / nh);
    const totalScale = baseScale * cropZoom;
    const outW = cropModal.circular ? 240 : 720;
    const outH = cropModal.circular ? 240 : Math.round(720 / (cropModal.aspectRatio || 0.6));
    const canvas = document.createElement('canvas');
    canvas.width = outW;
    canvas.height = outH;
    const ctx = canvas.getContext('2d');
    const factorX = outW / frameW;
    const factorY = outH / frameH;
    const drawW = nw * totalScale * factorX;
    const drawH = nh * totalScale * factorY;
    const dx = (outW - drawW) / 2 + cropOffset.x * factorX;
    const dy = (outH - drawH) / 2 + cropOffset.y * factorY;
    ctx.fillStyle = '#000';
    ctx.fillRect(0, 0, outW, outH);
    ctx.drawImage(img, dx, dy, drawW, drawH);
    const dataUrl = canvas.toDataURL('image/jpeg', 0.86);
    const done = cropModal.onDone;
    setCropModal(null);
    done(dataUrl);
  }

  function updateWallpaper(val) {
    setWallpaper(val);
    localStorage.setItem('lm_web_wallpaper', val);
  }

  async function updatePrivacy(key, val) {
    setPrivacy((prev) => {
      const next = { ...prev, [key]: val };
      localStorage.setItem('lm_web_privacy', JSON.stringify(next));
      return next;
    });
    if (key === 'showOnline') {
      wsClientRef.current?.send('privacy:update', { showOnline: val !== false });
    }
    if (key === 'disappearing') {
      const ttlMap = {
        '24 hours': 24 * 60 * 60 * 1000,
        '7 days': 7 * 24 * 60 * 60 * 1000,
        '90 days': 90 * 24 * 60 * 60 * 1000,
      };
      const ttl = ttlMap[val] || 0;
      if (ttl > 0) {
        const cutoff = Date.now() - ttl;
        const expired = messages.filter((m) => m.timestamp < cutoff);
        for (const m of expired) {
          await deleteMessageById(m.msgId);
        }
        if (expired.length > 0) {
          setMessages((prev) => prev.filter((m) => m.timestamp >= cutoff));
        }
      }
    }
  }

  function getWallpaperStyle() {
    if (wallpaper.startsWith('data:image/')) {
      return {
        backgroundImage: `linear-gradient(rgba(0,0,0,${theme === 'dark' ? 0.38 : 0.14}), rgba(0,0,0,${theme === 'dark' ? 0.38 : 0.14})), url("${wallpaper}")`,
        backgroundSize: 'cover',
        backgroundPosition: 'center',
      };
    }
    const dark = theme === 'dark';
    const map = {
      emerald: dark
        ? 'linear-gradient(135deg, #071e18, #0d382d)'
        : 'linear-gradient(135deg, #d6f5eb, #bdebd9)',
      midnight: dark
        ? 'linear-gradient(135deg, #0b111a, #17263a)'
        : 'linear-gradient(135deg, #dce7f5, #c4d7ef)',
      ocean: dark
        ? 'linear-gradient(135deg, #061b29, #0d354d)'
        : 'linear-gradient(135deg, #d8eefa, #bee0f5)',
      sand: dark
        ? 'linear-gradient(135deg, #211a12, #3a2e20)'
        : 'linear-gradient(135deg, #f5ead8, #ebd9be)',
      plum: dark
        ? 'linear-gradient(135deg, #1d1024, #331d3f)'
        : 'linear-gradient(135deg, #efe0f5, #e1c8eb)',
    };
    return map[wallpaper] ? { backgroundImage: map[wallpaper] } : undefined;
  }

  const chattedChatIds = useMemo(
    () => new Set(messages.map((m) => m.chatId)),
    [messages]
  );

  function toggleArchiveChat(chatId) {
    setArchivedChats((prev) => {
      const next = prev.includes(chatId)
        ? prev.filter((id) => id !== chatId)
        : [...prev, chatId];
      localStorage.setItem('lm_archived_chats', JSON.stringify(next));
      return next;
    });
    setChatContextMenu(null);
  }

  async function deleteChatHistory(chatId) {
    const toRemove = messages.filter((m) => m.chatId === chatId);
    for (const m of toRemove) {
      await deleteMessageById(m.msgId);
    }
    setMessages((prev) => prev.filter((m) => m.chatId !== chatId));
    setUnreadMap((prev) => {
      const copy = { ...prev };
      delete copy[chatId];
      return copy;
    });
    setArchivedChats((prev) => {
      const next = prev.filter((id) => id !== chatId);
      localStorage.setItem('lm_archived_chats', JSON.stringify(next));
      return next;
    });
    if (activeChat && `${activeChat.type}:${activeChat.id}` === chatId) {
      setActiveChat(null);
    }
    setChatContextMenu(null);
  }

  const filteredUsers = users.filter((u) => {
    const cid = `direct:${u.id}`;
    if (!chattedChatIds.has(cid)) return false;
    const isArchived = archivedChats.includes(cid);
    if (showArchived ? !isArchived : isArchived) return false;
    if (chatFilter === 'groups') return false;
    if (chatFilter === 'unread' && !(unreadMap[cid] > 0)) return false;
    return u.username.toLowerCase().includes(search.trim().toLowerCase());
  });
  const filteredGroups = groups.filter((g) => {
    const cid = `group:${g.id}`;
    if (!chattedChatIds.has(cid)) return false;
    const isArchived = archivedChats.includes(cid);
    if (showArchived ? !isArchived : isArchived) return false;
    if (chatFilter === 'unread' && !(unreadMap[cid] > 0)) return false;
    return g.name.toLowerCase().includes(search.trim().toLowerCase());
  });

  const activePeer =
    activeChat?.type === 'direct' ? userMap.get(activeChat.id) : null;
  const activeGroup =
    activeChat?.type === 'group' ? groups.find((g) => g.id === activeChat.id) : null;

  const activeTypingUser = activeChat ? typingMap[activeChat.id] : null;

  const totalUnread = Object.values(unreadMap).reduce((sum, n) => sum + (n || 0), 0);

  return (
    <div className="app-shell" onClick={() => setChatContextMenu(null)}>
      {/* Far-Left WhatsApp Navigation Rail */}
      <nav className={`wa-nav-rail ${activeChat ? 'hidden-mobile' : ''}`}>
        <div className="wa-rail-group">
          <button
            type="button"
            className={`wa-rail-btn ${sidebarTab === 'chats' && chatFilter !== 'groups' ? 'active' : ''}`}
            title="Chats"
            onClick={() => {
              setSidebarTab('chats');
              setShowArchived(false);
              setChatFilter('all');
            }}
          >
            <MessageSquare size={20} />
            {totalUnread > 0 && <span className="wa-rail-badge">{totalUnread}</span>}
          </button>
          <button
            type="button"
            className={`wa-rail-btn ${sidebarTab === 'calls' ? 'active' : ''}`}
            title="Calls"
            onClick={() => {
              setSidebarTab('calls');
              setShowArchived(false);
            }}
          >
            <Phone size={20} />
          </button>
          <button
            type="button"
            className="wa-rail-btn"
            title={`LAN Status (${wsStatus.toUpperCase()})`}
            onClick={openDiscoveryModal}
          >
            <Radio size={20} />
            <span className={`wa-rail-dot ${wsStatus === 'connected' ? 'online' : ''}`} />
          </button>
          <button
            type="button"
            className={`wa-rail-btn ${sidebarTab === 'chats' && chatFilter === 'groups' ? 'active' : ''}`}
            title="Groups"
            onClick={() => {
              setSidebarTab('chats');
              setShowArchived(false);
              setChatFilter('groups');
            }}
          >
            <Users size={20} />
          </button>
        </div>

        <div className="wa-rail-group">
          <button
            type="button"
            className="wa-rail-btn"
            title="Toggle Theme"
            onClick={() => setTheme((t) => (t === 'light' ? 'dark' : 'light'))}
          >
            {theme === 'light' ? <Moon size={20} /> : <Sun size={20} />}
          </button>
          <button
            type="button"
            className={`wa-rail-btn ${sidebarTab === 'settings' ? 'active' : ''}`}
            title="Settings"
            onClick={() => {
              setSidebarTab('settings');
              setSettingsSection('menu');
            }}
          >
            <Settings size={20} />
          </button>
          <button
            type="button"
            className="wa-rail-avatar-btn"
            title={profile.username || 'Profile'}
            onClick={() => {
              setSidebarTab('settings');
              setSettingsSection('menu');
            }}
          >
            <div className="avatar" style={{ width: 32, height: 32, fontSize: 13 }}>
              <AvatarContent avatar={profile.avatar} name={profile.username || 'U'} />
            </div>
          </button>
        </div>
      </nav>

      {/* Sidebar */}
      <aside className={`sidebar ${activeChat ? 'hidden-mobile' : ''}`}>
        <div className="wa-sidebar-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            {((showArchived && sidebarTab === 'chats') || sidebarTab === 'settings') && (
              <button
                type="button"
                className="icon-btn"
                onClick={() => {
                  if (sidebarTab === 'settings') {
                    if (settingsSection !== 'menu') {
                      setSettingsSection('menu');
                    } else {
                      setSidebarTab('chats');
                    }
                  } else {
                    setShowArchived(false);
                  }
                }}
                title="Back"
              >
                <ArrowLeft size={19} />
              </button>
            )}
            <span className="wa-sidebar-title">
              {sidebarTab === 'calls'
                ? 'Calls'
                : sidebarTab === 'settings'
                  ? (settingsSection === 'menu'
                      ? 'Settings'
                      : settingsSection === 'privacy'
                        ? 'Privacy'
                        : settingsSection === 'chats'
                          ? 'Chats & Wallpaper'
                          : 'LAN & Network')
                  : showArchived
                    ? 'Archived'
                    : 'MeshChat'}
            </span>
          </div>
          {sidebarTab !== 'settings' && (
            <div className="icon-actions">
              <button
                className="icon-btn"
                title="Settings & LAN"
                onClick={() => {
                  setSidebarTab('settings');
                  setSettingsSection('menu');
                }}
              >
                <MoreVertical size={19} />
              </button>
              <button
                className="wa-plus-btn"
                title="New Chat"
                onClick={() => setShowNewChatModal(true)}
              >
                <Plus size={18} />
              </button>
            </div>
          )}
        </div>

        {sidebarTab !== 'settings' && (
          <div className="search-box">
            <div className="wa-search-inner">
              <Search size={16} className="wa-search-icon" />
              <input
                placeholder={sidebarTab === 'calls' ? 'Search peers to call' : 'Search or start a new chat'}
                value={search}
                onChange={(e) => setSearch(e.target.value)}
              />
            </div>
          </div>
        )}

        {sidebarTab === 'chats' && !showArchived && (
          <div className="filter-pills">
            {[
              ['all', 'All'],
              ['unread', 'Unread'],
              ['groups', 'Groups'],
            ].map(([key, label]) => (
              <button
                key={key}
                type="button"
                className={`filter-pill ${chatFilter === key ? 'active' : ''}`}
                onClick={() => setChatFilter(key)}
              >
                {label}
              </button>
            ))}
          </div>
        )}

        {sidebarTab === 'settings' ? (
          <div className="chat-list wa-settings-list">
            {settingsSection === 'menu' && (
              <>
                <div className="chat-item" onClick={() => setShowOnboarding(true)}>
                  <div className="avatar" style={{ width: 52, height: 52, fontSize: 18 }}>
                    <AvatarContent avatar={profile.avatar} name={profile.username || 'U'} />
                  </div>
                  <div className="chat-item-meta">
                    <div className="chat-item-name" style={{ fontSize: 16 }}>
                      {profile.username || 'User'}
                    </div>
                    <div className="chat-item-preview">
                      {wsStatus === 'connected' ? 'Online on LAN • AES-GCM' : 'Tap to edit profile & key'}
                    </div>
                  </div>
                </div>
                <div className="wa-settings-divider" />
                <button type="button" className="wa-settings-row" onClick={() => setShowOnboarding(true)}>
                  <Settings size={19} />
                  <div>
                    <div className="wa-settings-title">Account</div>
                    <div className="wa-settings-sub">Username, photo, UUID, shared AES-GCM key</div>
                  </div>
                </button>
                <button type="button" className="wa-settings-row" onClick={() => setSettingsSection('privacy')}>
                  <Lock size={19} />
                  <div>
                    <div className="wa-settings-title">Privacy</div>
                    <div className="wa-settings-sub">Last seen, read receipts, typing, previews</div>
                  </div>
                </button>
                <button type="button" className="wa-settings-row" onClick={() => setSettingsSection('chats')}>
                  <ImageIcon size={19} />
                  <div>
                    <div className="wa-settings-title">Chats &amp; Wallpaper</div>
                    <div className="wa-settings-sub">Chat wallpaper, theme</div>
                  </div>
                </button>
                <button type="button" className="wa-settings-row" onClick={() => setSettingsSection('lan')}>
                  <Wifi size={19} />
                  <div>
                    <div className="wa-settings-title">LAN &amp; Network</div>
                    <div className="wa-settings-sub">WebSocket: {wsStatus.toUpperCase()} • Discovery</div>
                  </div>
                </button>
              </>
            )}

            {settingsSection === 'privacy' && (
              <div className="wa-settings-subpage">
                <label className="wa-toggle-row">
                  <div>
                    <div className="wa-settings-title">Last seen &amp; online</div>
                    <div className="wa-settings-sub">{privacy.showOnline ? 'Everyone on LAN' : 'Nobody'}</div>
                  </div>
                  <input
                    type="checkbox"
                    checked={!!privacy.showOnline}
                    onChange={(e) => updatePrivacy('showOnline', e.target.checked)}
                  />
                </label>
                <label className="wa-toggle-row">
                  <div>
                    <div className="wa-settings-title">Read receipts</div>
                    <div className="wa-settings-sub">Send and display read status</div>
                  </div>
                  <input
                    type="checkbox"
                    checked={!!privacy.readReceipts}
                    onChange={(e) => updatePrivacy('readReceipts', e.target.checked)}
                  />
                </label>
                <label className="wa-toggle-row">
                  <div>
                    <div className="wa-settings-title">Typing indicators</div>
                    <div className="wa-settings-sub">Show when you are typing</div>
                  </div>
                  <input
                    type="checkbox"
                    checked={!!privacy.showTyping}
                    onChange={(e) => updatePrivacy('showTyping', e.target.checked)}
                  />
                </label>
                <label className="wa-toggle-row">
                  <div>
                    <div className="wa-settings-title">Hide message previews</div>
                    <div className="wa-settings-sub">Mask snippets in the chat list</div>
                  </div>
                  <input
                    type="checkbox"
                    checked={!!privacy.hidePreviews}
                    onChange={(e) => updatePrivacy('hidePreviews', e.target.checked)}
                  />
                </label>
                <div className="wa-toggle-row">
                  <div>
                    <div className="wa-settings-title">Default message timer</div>
                    <div className="wa-settings-sub">Disappearing messages</div>
                  </div>
                  <select
                    value={privacy.disappearing || 'Off'}
                    onChange={(e) => updatePrivacy('disappearing', e.target.value)}
                    className="wa-select"
                  >
                    <option value="Off">Off</option>
                    <option value="24 hours">24 hours</option>
                    <option value="7 days">7 days</option>
                    <option value="90 days">90 days</option>
                  </select>
                </div>
              </div>
            )}

            {settingsSection === 'chats' && (
              <div className="wa-settings-subpage">
                <div className="section-label">Chat Wallpaper</div>
                <div className="wa-wallpaper-grid">
                  {[
                    ['default', 'Classic', '#efeae2'],
                    ['emerald', 'Emerald', '#0d382d'],
                    ['midnight', 'Midnight', '#17263a'],
                    ['ocean', 'Ocean', '#0d354d'],
                    ['sand', 'Sand', '#8c6d46'],
                    ['plum', 'Plum', '#4a2559'],
                  ].map(([id, label, color]) => (
                    <button
                      key={id}
                      type="button"
                      className={`wa-wp-swatch ${wallpaper === id ? 'active' : ''}`}
                      style={{ background: color }}
                      onClick={() => updateWallpaper(id)}
                    >
                      <span>{label}</span>
                    </button>
                  ))}
                </div>
                <div style={{ display: 'flex', gap: 8, padding: '10px 14px' }}>
                  <label className="btn btn-secondary" style={{ flex: 1, textAlign: 'center', cursor: 'pointer' }}>
                    Choose Photo
                    <input
                      type="file"
                      accept="image/*"
                      style={{ display: 'none' }}
                      onChange={(e) => {
                        const file = e.target.files?.[0];
                        if (!file) return;
                        openImageCropper(file, {
                          circular: false,
                          aspectRatio: 0.6,
                          onDone: (dataUrl) => updateWallpaper(dataUrl),
                        });
                      }}
                    />
                  </label>
                  <button type="button" className="btn btn-secondary" onClick={() => updateWallpaper('default')}>
                    Reset
                  </button>
                </div>
                <div className="wa-settings-divider" />
                <label className="wa-toggle-row">
                  <div>
                    <div className="wa-settings-title">Dark Theme</div>
                    <div className="wa-settings-sub">{theme === 'dark' ? 'Dark' : 'Light'}</div>
                  </div>
                  <input
                    type="checkbox"
                    checked={theme === 'dark'}
                    onChange={() => setTheme((t) => (t === 'light' ? 'dark' : 'light'))}
                  />
                </label>
              </div>
            )}

            {settingsSection === 'lan' && (
              <div className="wa-settings-subpage">
                <div className="wa-toggle-row">
                  <div>
                    <div className="wa-settings-title">WebSocket Status</div>
                    <div className="wa-settings-sub">{wsStatus.toUpperCase()} • AES-GCM-256</div>
                  </div>
                  <span className={`conn-badge ${wsStatus}`}>{wsStatus}</span>
                </div>
                <div style={{ padding: '12px 14px' }}>
                  <button
                    type="button"
                    className="btn btn-primary"
                    style={{ width: '100%' }}
                    onClick={openDiscoveryModal}
                  >
                    View LAN Discovery URLs
                  </button>
                </div>
              </div>
            )}
          </div>
        ) : sidebarTab === 'calls' ? (
          <div className="chat-list">
            <div className="section-label">Call a LAN Peer</div>
            {users.filter((u) => u.username.toLowerCase().includes(search.trim().toLowerCase())).length === 0 && (
              <div style={{ padding: '14px', fontSize: 13, color: 'var(--text-secondary)' }}>
                No LAN peers available to call yet.
              </div>
            )}
            {users
              .filter((u) => u.username.toLowerCase().includes(search.trim().toLowerCase()))
              .map((u) => (
                <div key={u.id} className="chat-item">
                  <div className="avatar">
                    <AvatarContent avatar={u.avatar} name={u.username} />
                    <span className={`status-dot ${u.online ? 'online' : ''}`} />
                  </div>
                  <div className="chat-item-meta">
                    <div className="chat-item-top">
                      <span className="chat-item-name">{u.username}</span>
                    </div>
                    <div className="chat-item-sub">
                      <span className="chat-item-preview">
                        {u.online ? 'Online on LAN' : 'Offline'}
                      </span>
                    </div>
                  </div>
                  <div style={{ display: 'flex', gap: 4 }}>
                    <button
                      type="button"
                      className="icon-btn"
                      title="Voice Call"
                      disabled={!u.online}
                      onClick={() => startVoiceCall(u.id, false)}
                    >
                      <Phone size={18} color={u.online ? '#25d366' : undefined} />
                    </button>
                    <button
                      type="button"
                      className="icon-btn"
                      title="Video Call"
                      disabled={!u.online}
                      onClick={() => startVoiceCall(u.id, true)}
                    >
                      <Video size={18} color={u.online ? '#25d366' : undefined} />
                    </button>
                  </div>
                </div>
              ))}
          </div>
        ) : (
          <div className="chat-list">
            {!showArchived && archivedChats.length > 0 && (
              <div
                className="chat-item"
                onClick={() => setShowArchived(true)}
                style={{ paddingTop: 10, paddingBottom: 10 }}
              >
                <div
                  className="avatar"
                  style={{ background: 'transparent', color: '#25d366' }}
                >
                  <Archive size={20} />
                </div>
                <div className="chat-item-meta">
                  <div className="chat-item-top">
                    <span className="chat-item-name">Archived</span>
                    <span className="unread-badge">{archivedChats.length}</span>
                  </div>
                </div>
              </div>
            )}

            {filteredGroups.map((g) => {
              const chatId = `group:${g.id}`;
              const lastMsg = [...messages].reverse().find((m) => m.chatId === chatId);
              const unread = unreadMap[chatId] || 0;
              return (
                <div
                  key={g.id}
                  className={`chat-item ${activeChat?.id === g.id ? 'active' : ''}`}
                  onClick={() => setActiveChat({ type: 'group', id: g.id })}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    e.stopPropagation();
                    setChatContextMenu({
                      x: e.clientX,
                      y: e.clientY,
                      chatId,
                      title: g.name,
                    });
                  }}
                >
                  <div className="avatar group">
                    {g.avatar ? <img src={g.avatar} alt={g.name} /> : <Users size={18} />}
                  </div>
                  <div className="chat-item-meta">
                    <div className="chat-item-top">
                      <span className="chat-item-name">{g.name}</span>
                      <span className="chat-item-time">{formatTime(lastMsg?.timestamp)}</span>
                    </div>
                    <div className="chat-item-sub">
                      <span className="chat-item-preview">
                        {typingMap[g.id]
                          ? 'Someone is typing...'
                          : lastMsg
                            ? (privacy.hidePreviews ? 'Message hidden' : formatMessagePreview(lastMsg))
                            : `${g.memberIds.length} members`}
                      </span>
                      {unread > 0 && <span className="unread-badge">{unread}</span>}
                    </div>
                  </div>
                </div>
              );
            })}

            {filteredGroups.length === 0 && filteredUsers.length === 0 && (
              <div style={{ padding: '24px 16px', fontSize: 13, color: 'var(--text-secondary)', textAlign: 'center' }}>
                {showArchived
                  ? 'No archived chats.'
                  : 'No chats yet. Click + to start a chat with a peer on your LAN.'}
              </div>
            )}

            {filteredUsers.map((u) => {
              const chatId = `direct:${u.id}`;
              const lastMsg = [...messages].reverse().find((m) => m.chatId === chatId);
              const unread = unreadMap[chatId] || 0;
              return (
                <div
                  key={u.id}
                  className={`chat-item ${activeChat?.id === u.id ? 'active' : ''}`}
                  onClick={() => setActiveChat({ type: 'direct', id: u.id })}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    e.stopPropagation();
                    setChatContextMenu({
                      x: e.clientX,
                      y: e.clientY,
                      chatId,
                      title: u.username,
                    });
                  }}
                >
                  <div className="avatar">
                    <AvatarContent avatar={u.avatar} name={u.username} />
                    <span className={`status-dot ${u.online ? 'online' : ''}`} />
                  </div>
                  <div className="chat-item-meta">
                    <div className="chat-item-top">
                      <span className="chat-item-name">{u.username}</span>
                      <span className="chat-item-time">{formatTime(lastMsg?.timestamp)}</span>
                    </div>
                    <div className="chat-item-sub">
                      <span className="chat-item-preview">
                        {typingMap[u.id]
                          ? 'typing...'
                          : lastMsg
                            ? (privacy.hidePreviews ? 'Message hidden' : formatMessagePreview(lastMsg))
                            : u.online
                              ? 'Online on LAN'
                              : 'Offline (store & forward)'}
                      </span>
                      {unread > 0 && <span className="unread-badge">{unread}</span>}
                    </div>
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </aside>

      {/* Main Chat Pane */}
      <main className={`chat-pane ${!activeChat ? 'hidden-mobile' : ''}`}>
        <audio ref={remoteAudioRef} autoPlay />

        {callState?.video && callState.status !== 'incoming' && (
          <div className="video-call-overlay">
            <div className="video-call-stage">
              <video ref={remoteVideoRef} autoPlay playsInline className="video-remote" />
              <video ref={localVideoRef} autoPlay muted playsInline className="video-local-pip" />
              {callState.status === 'calling' && (
                <div
                  style={{
                    position: 'absolute',
                    top: 20,
                    left: 20,
                    padding: '8px 14px',
                    borderRadius: 20,
                    background: 'rgba(0,0,0,0.6)',
                    color: '#fff',
                  }}
                >
                  Calling {userMap.get(callState.peerId)?.username || 'Peer'}...
                </div>
              )}
            </div>
            <div className="call-bar" style={{ justifyContent: 'center' }}>
              <button className="btn btn-secondary" onClick={toggleMute}>
                {callState.muted ? <MicOff size={16} /> : <Mic size={16} />}
                {callState.muted ? 'Unmute' : 'Mute'}
              </button>
              <button className="btn btn-danger" onClick={endVoiceCall}>
                <PhoneOff size={16} /> End Video Call
              </button>
            </div>
          </div>
        )}

        {callState && (
          <div className="call-bar">
            <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
              <PhoneCall size={20} />
              <div>
                <div style={{ fontWeight: 700, fontSize: 14 }}>
                  {userMap.get(callState.peerId)?.username || 'LAN Peer'}
                </div>
                <div style={{ fontSize: 12, opacity: 0.9 }}>
                  {callState.status === 'incoming'
                    ? 'Incoming WebRTC voice call...'
                    : callState.status === 'calling'
                      ? 'Calling...'
                      : `Connected • ${Math.floor(callSeconds / 60)}:${String(callSeconds % 60).padStart(2, '0')}`}
                </div>
              </div>
            </div>
            <div className="call-actions">
              {callState.status === 'incoming' && (
                <button className="btn btn-primary" onClick={acceptVoiceCall}>
                  <Phone size={16} /> Accept
                </button>
              )}
              {callState.status === 'connected' && (
                <button className="btn btn-secondary" onClick={toggleMute}>
                  {callState.muted ? <MicOff size={16} /> : <Mic size={16} />}
                  {callState.muted ? 'Unmute' : 'Mute'}
                </button>
              )}
              <button className="btn btn-danger" onClick={endVoiceCall}>
                <PhoneOff size={16} /> End
              </button>
            </div>
          </div>
        )}

        {!activeChat ? (
          <div className="empty-pane">
            <div className="wa-empty-center">
              <div className="wa-empty-card">
                <div className="wa-empty-hero">
                  <PhoneCall size={30} color="#25d366" />
                </div>
                <h2 className="wa-empty-title">Voice and video calling is available</h2>
                <p className="wa-empty-sub">
                  Make end-to-end encrypted voice &amp; video calls and share files over your local LAN.
                </p>
                <button
                  type="button"
                  className="wa-empty-cta"
                  onClick={() => setSidebarTab('calls')}
                >
                  Go to Calls
                </button>
              </div>

              <div className="wa-quick-actions">
                <button
                  type="button"
                  className="wa-quick-item"
                  onClick={() => setShowGroupModal(true)}
                >
                  <span className="wa-quick-circle"><Users size={18} /></span>
                  <span>New group</span>
                </button>
                <button
                  type="button"
                  className="wa-quick-item"
                  onClick={openDiscoveryModal}
                >
                  <span className="wa-quick-circle"><Wifi size={18} /></span>
                  <span>LAN peers</span>
                </button>
                <button
                  type="button"
                  className="wa-quick-item"
                  onClick={() => setTheme((t) => (t === 'light' ? 'dark' : 'light'))}
                >
                  <span className="wa-quick-circle">
                    {theme === 'light' ? <Moon size={18} /> : <Sun size={18} />}
                  </span>
                  <span>Appearance</span>
                </button>
                <button
                  type="button"
                  className="wa-quick-item"
                  onClick={() => {
                    setSidebarTab('settings');
                    setSettingsSection('menu');
                  }}
                >
                  <span className="wa-quick-circle"><Settings size={18} /></span>
                  <span>Settings</span>
                </button>
              </div>

              {!isCryptoAvailable() && (
                <p style={{ color: 'var(--danger)', fontSize: 13, maxWidth: 420, marginTop: 14 }}>
                  Warning: WebCrypto is disabled on insecure HTTP LAN origins in this browser. Use
                  HTTPS, localhost, or the Android/iOS app for full encryption.
                </p>
              )}
            </div>

            <div className="wa-e2ee-footer">
              <Lock size={12} /> Your personal messages are end-to-end encrypted (AES-GCM-256)
            </div>
          </div>
        ) : (
          <>
            <div className="header-bar">
              <div
                className="profile-pill"
                style={activeChat.type === 'group' ? { cursor: 'pointer' } : undefined}
                onClick={() => {
                  if (activeChat.type === 'group') setShowGroupInfo(true);
                }}
              >
                <button
                  className="icon-btn mobile-back"
                  onClick={(e) => {
                    e.stopPropagation();
                    setActiveChat(null);
                  }}
                  title="Back"
                >
                  <ArrowLeft size={20} />
                </button>
                <div className={`avatar ${activeChat.type === 'group' ? 'group' : ''}`}>
                  {activeChat.type === 'group' ? (
                    activeGroup?.avatar ? (
                      <img src={activeGroup.avatar} alt={activeGroup.name} />
                    ) : (
                      <Users size={18} />
                    )
                  ) : (
                    <AvatarContent avatar={activePeer?.avatar} name={activePeer?.username} />
                  )}
                </div>
                <div>
                  <div style={{ fontWeight: 700, fontSize: 15 }}>
                    {activeChat.type === 'group' ? activeGroup?.name : activePeer?.username}
                  </div>
                  <div style={{ fontSize: 12, color: 'var(--text-secondary)' }}>
                    {activeTypingUser
                      ? 'typing...'
                      : activeChat.type === 'group'
                        ? `${activeGroup?.memberIds.length || 0} members • Tap for Group Info`
                        : activePeer?.online
                          ? 'online'
                          : 'offline (queued delivery)'}
                  </div>
                </div>
              </div>
              {activeChat.type === 'direct' && (
                <div className="icon-actions">
                  <button
                    className="icon-btn"
                    title="WebRTC Video Call"
                    onClick={() => startVoiceCall(activeChat.id, true)}
                    disabled={!activePeer?.online}
                  >
                    <Video size={20} />
                  </button>
                  <button
                    className="icon-btn"
                    title="WebRTC Voice Call"
                    onClick={() => startVoiceCall(activeChat.id, false)}
                    disabled={!activePeer?.online}
                  >
                    <Phone size={20} />
                  </button>
                </div>
              )}
            </div>

            <div className="messages-scroll" style={getWallpaperStyle()}>
              {activeMessages.map((m) => {
                const isOut = m.senderId === profile.id;
                const senderName = userMap.get(m.senderId)?.username || m.senderId.slice(0, 8);
                const rich = m.kind === 'text' ? parseRichPayload(m.text) : null;
                return (
                  <div
                    key={m.msgId}
                    className={`msg-row ${isOut ? 'out' : 'in'}`}
                    onContextMenu={(e) => {
                      e.preventDefault();
                      setContextMenu({
                        x: Math.min(e.clientX, window.innerWidth - 210),
                        y: Math.min(e.clientY, window.innerHeight - 250),
                        msg: m,
                        rich,
                        isOut,
                      });
                    }}
                  >
                    <div
                      className="msg-bubble"
                      style={
                        rich?.__lmType === 'sticker'
                          ? { background: 'transparent', boxShadow: 'none', padding: 4 }
                          : undefined
                      }
                    >
                      {!isOut && activeChat.type === 'group' && (
                        <div className="msg-sender">{senderName}</div>
                      )}
                      {m.kind === 'voice' ? (
                        <VoicePlayer noteId={m.msgId} durationMs={m.durationMs} />
                      ) : rich?.__lmType === 'sticker' ? (
                        <div style={{ fontSize: 64, lineHeight: 1.1 }}>{rich.emoji}</div>
                      ) : rich?.__lmType === 'photo' ? (
                        <img
                          src={rich.dataUrl}
                          alt={rich.name || 'Photo'}
                          style={{ maxWidth: 260, borderRadius: 8, display: 'block' }}
                        />
                      ) : rich?.__lmType === 'document' ? (
                        <a
                          href={rich.dataUrl}
                          download={rich.name || 'document'}
                          style={{
                            display: 'flex',
                            alignItems: 'center',
                            gap: 8,
                            color: 'inherit',
                            textDecoration: 'none',
                            fontWeight: 600,
                          }}
                        >
                          <FileText size={22} />
                          <div>
                            <div>{rich.name}</div>
                            <div style={{ fontSize: 11, opacity: 0.75 }}>
                              {formatBytes(rich.size)} • Click to download
                            </div>
                          </div>
                        </a>
                      ) : rich?.__lmType === 'location' ? (
                        <a
                          href={`https://maps.google.com/?q=${rich.lat},${rich.lng}`}
                          target="_blank"
                          rel="noreferrer"
                          style={{ color: 'inherit', textDecoration: 'none', display: 'block', width: 220 }}
                        >
                          <div
                            style={{
                              height: 120,
                              borderRadius: 8,
                              overflow: 'hidden',
                              position: 'relative',
                              background: '#e6efe8',
                              marginBottom: 6,
                              border: '1px solid var(--border)',
                            }}
                          >
                            <iframe
                              title="Shared Location Map"
                              src={`https://www.openstreetmap.org/export/embed.html?bbox=${Number(rich.lng) - 0.006},${Number(rich.lat) - 0.004},${Number(rich.lng) + 0.006},${Number(rich.lat) + 0.004}&layer=mapnik&marker=${rich.lat},${rich.lng}`}
                              style={{ width: '100%', height: '100%', border: 0, pointerEvents: 'none' }}
                            />
                          </div>
                          <div style={{ display: 'flex', alignItems: 'center', gap: 6, fontWeight: 600 }}>
                            <MapPin size={16} color="#ea0038" /> {rich.label || 'Shared Location'}
                          </div>
                          <div style={{ fontSize: 11.5, marginTop: 2, opacity: 0.8 }}>
                            {Number(rich.lat).toFixed(5)}, {Number(rich.lng).toFixed(5)} • Open in Maps
                          </div>
                        </a>
                      ) : rich?.__lmType === 'contact' ? (
                        <div>
                          <div style={{ display: 'flex', alignItems: 'center', gap: 6, fontWeight: 600 }}>
                            <Contact size={18} /> {rich.name}
                          </div>
                          <div style={{ fontSize: 12.5, opacity: 0.85, marginTop: 2 }}>
                            {rich.phone}
                          </div>
                        </div>
                      ) : rich?.__lmType === 'event' ? (
                        <div>
                          <div style={{ display: 'flex', alignItems: 'center', gap: 6, fontWeight: 700 }}>
                            <Calendar size={18} /> {rich.title}
                          </div>
                          <div style={{ fontSize: 12.5, marginTop: 4 }}>{rich.when}</div>
                          {rich.where && (
                            <div style={{ fontSize: 12, opacity: 0.8 }}>{rich.where}</div>
                          )}
                        </div>
                      ) : rich?.__lmType === 'reply' ? (
                        <div>
                          <div
                            style={{
                              padding: '5px 8px',
                              marginBottom: 6,
                              borderRadius: 6,
                              background: 'rgba(0,0,0,0.08)',
                              borderLeft: '3px solid var(--accent)',
                              fontSize: 12,
                              color: 'var(--text-secondary)',
                            }}
                          >
                            {rich.replyText}
                          </div>
                          <div className="msg-text">{rich.text}</div>
                        </div>
                      ) : rich?.__lmType === 'poll' ? (
                        <div style={{ minWidth: 210 }}>
                          <div style={{ fontWeight: 700, marginBottom: 6 }}>📊 {rich.question}</div>
                          {(rich.options || []).map((opt, idx) => {
                            const votesObj = pollVotes[rich.pollId] || {};
                            const count = Object.values(votesObj).filter((v) => v === idx).length;
                            const myVote = votesObj[profile.id] === idx;
                            return (
                              <button
                                key={idx}
                                type="button"
                                onClick={() => voteOnPoll(rich.pollId, idx)}
                                style={{
                                  display: 'flex',
                                  justifyContent: 'space-between',
                                  width: '100%',
                                  padding: '6px 10px',
                                  marginBottom: 4,
                                  borderRadius: 6,
                                  border: myVote
                                    ? '1.5px solid var(--accent)'
                                    : '1px solid var(--border)',
                                  background: 'var(--bg-hover)',
                                  color: 'var(--text-primary)',
                                  cursor: 'pointer',
                                }}
                              >
                                <span>{opt}</span>
                                <strong>{count}</strong>
                              </button>
                            );
                          })}
                        </div>
                      ) : (
                        <div className="msg-text">{m.text}</div>
                      )}
                      <div className="msg-footer">
                        {starredIds[m.msgId] && <Star size={10} color="#f59e0b" fill="#f59e0b" />}
                        {isOut && Date.now() - m.timestamp <= 15 * 60 * 1000 && (
                          <button
                            type="button"
                            title="Delete for everyone (within 15 min)"
                            onClick={async () => {
                              await sendEncryptedContent(
                                JSON.stringify({ __lmType: 'delete_msg', targetMsgId: m.msgId }),
                                { saveLocally: false }
                              );
                              await deleteMessageById(m.msgId);
                              setMessages((prev) => prev.filter((x) => x.msgId !== m.msgId));
                            }}
                            style={{
                              border: 'none',
                              background: 'transparent',
                              color: 'inherit',
                              cursor: 'pointer',
                              padding: 0,
                              display: 'inline-flex',
                            }}
                          >
                            <Trash2 size={11} />
                          </button>
                        )}
                        {m.kind === 'text' && rich?.__lmType !== 'photo' && rich?.__lmType !== 'document' && (
                          <button
                            type="button"
                            title="Copy message"
                            onClick={() => {
                              const copyVal =
                                rich?.__lmType === 'location'
                                  ? `${rich.lat}, ${rich.lng}`
                                  : rich?.__lmType === 'contact'
                                  ? `${rich.name} (${rich.phone})`
                                  : rich?.__lmType === 'event'
                                  ? `${rich.title} • ${rich.when}`
                                  : rich?.__lmType === 'poll'
                                  ? rich.question
                                  : rich?.__lmType === 'sticker'
                                  ? rich.emoji
                                  : m.text;
                              navigator.clipboard?.writeText(copyVal);
                            }}
                            style={{
                              border: 'none',
                              background: 'transparent',
                              color: 'inherit',
                              cursor: 'pointer',
                              padding: 0,
                              display: 'inline-flex',
                            }}
                          >
                            <Copy size={11} />
                          </button>
                        )}
                        <Lock size={10} />
                        <span>{formatTime(m.timestamp)}</span>
                        {isOut && <span className="wa-ticks">✓✓</span>}
                      </div>
                    </div>
                  </div>
                );
              })}
              <div ref={messagesEndRef} />
            </div>

            {replyingTo && (
              <div className="reply-banner">
                <div style={{ minWidth: 0 }}>
                  <div style={{ fontSize: 11.5, fontWeight: 700, color: 'var(--accent)' }}>Replying</div>
                  <div style={{ fontSize: 12.5, color: 'var(--text-secondary)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                    {formatMessagePreview(replyingTo)}
                  </div>
                </div>
                <button type="button" className="icon-btn" onClick={() => setReplyingTo(null)}>✕</button>
              </div>
            )}

            <form className="composer" onSubmit={handleSendText}>
              {showAttachMenu && (
                <div className="attach-menu">
                  <div className="attach-grid">
                    <label className="attach-tile">
                      <ImageIcon size={20} color="#00a884" />
                      <span>Photo</span>
                      <input type="file" accept="image/*" style={{ display: 'none' }} onChange={handleSendPhoto} />
                    </label>
                    <label className="attach-tile">
                      <FileText size={20} color="#7f66ff" />
                      <span>Document</span>
                      <input type="file" style={{ display: 'none' }} onChange={handleSendDocument} />
                    </label>
                    <button type="button" className="attach-tile" onClick={handleSendLocation}>
                      <MapPin size={20} color="#00a884" />
                      <span>Location</span>
                    </button>
                    <button
                      type="button"
                      className="attach-tile"
                      onClick={() => {
                        setShowAttachMenu(false);
                        setRichModal('poll');
                      }}
                    >
                      <Vote size={20} color="#ffbc38" />
                      <span>Poll</span>
                    </button>
                    <button
                      type="button"
                      className="attach-tile"
                      onClick={() => {
                        setShowAttachMenu(false);
                        setRichModal('contact');
                      }}
                    >
                      <Contact size={20} color="#009de2" />
                      <span>Contact</span>
                    </button>
                    <button
                      type="button"
                      className="attach-tile"
                      onClick={() => {
                        setShowAttachMenu(false);
                        setRichModal('event');
                      }}
                    >
                      <Calendar size={20} color="#ef4444" />
                      <span>Event</span>
                    </button>
                  </div>
                </div>
              )}

              {showStickerTray && (
                <div className="sticker-tray">
                  <div className="sticker-grid">
                    {STICKER_PACK.map((st) => (
                      <button
                        key={st}
                        type="button"
                        className="sticker-btn"
                        onClick={async () => {
                          setShowStickerTray(false);
                          await sendEncryptedContent(JSON.stringify({ __lmType: 'sticker', emoji: st }));
                        }}
                      >
                        {st}
                      </button>
                    ))}
                  </div>
                </div>
              )}

              <button
                type="button"
                className="icon-btn"
                title="Stickers"
                onClick={() => {
                  setShowStickerTray((v) => !v);
                  setShowAttachMenu(false);
                }}
              >
                <Smile size={20} />
              </button>
              <button
                type="button"
                className="icon-btn"
                title="Attach"
                onClick={() => {
                  setShowAttachMenu((v) => !v);
                  setShowStickerTray(false);
                }}
              >
                <Paperclip size={20} />
              </button>
              <input
                placeholder="Type an encrypted message..."
                value={draft}
                onChange={(e) => handleDraftChange(e.target.value)}
              />
              {draft.trim() ? (
                <button type="submit" className="send-btn" title="Send">
                  <Send size={18} />
                </button>
              ) : (
                <button
                  type="button"
                  className={`ptt-btn ${isRecording ? 'recording' : ''}`}
                  title={isRecording ? 'Stop & Send Voice Note' : 'Push-to-Talk Voice Note'}
                  onClick={togglePushToTalk}
                >
                  {isRecording ? <Square size={18} /> : <Mic size={19} />}
                </button>
              )}
            </form>
          </>
        )}
      </main>

      {/* Onboarding / Settings Modal */}
      {showOnboarding && (
        <div className="modal-backdrop">
          <form className="modal-card" onSubmit={saveOnboarding}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 10, marginBottom: 6 }}>
              <img src="/icon.svg" alt="MeshChat" style={{ width: 34, height: 34, borderRadius: 9 }} />
              <h2 style={{ margin: 0 }}>MeshChat Setup</h2>
            </div>
            <p className="modal-sub">
              Configure your local identity and shared AES-GCM passphrase. Devices with the same
              passphrase can decrypt each other&apos;s messages.
            </p>

            <div className="form-group">
              <label>Your UUID (Share with peers)</label>
              <div className="uuid-row">
                <code>{profile.id}</code>
                <button type="button" className="btn btn-secondary" onClick={copyUuid}>
                  {copiedId ? <Check size={15} /> : <Copy size={15} />}
                  {copiedId ? 'Copied' : 'Copy'}
                </button>
              </div>
            </div>

            <div className="form-group">
              <label>Username</label>
              <input
                required
                placeholder="e.g. Alice"
                value={profile.username}
                onChange={(e) => setProfile({ ...profile, username: e.target.value })}
              />
            </div>

            <div className="form-group">
              <label>Profile Photo</label>
              <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
                <div className="avatar" style={{ width: 52, height: 52, fontSize: 19 }}>
                  <AvatarContent avatar={profile.avatar} name={profile.username || 'U'} />
                </div>
                <label className="btn btn-secondary" style={{ margin: 0, cursor: 'pointer' }}>
                  Upload Photo
                  <input
                    type="file"
                    accept="image/*"
                    style={{ display: 'none' }}
                    onChange={(e) => {
                      const file = e.target.files?.[0];
                      if (!file) return;
                      openImageCropper(file, {
                        circular: true,
                        aspectRatio: 1,
                        onDone: (dataUrl) => setProfile((prev) => ({ ...prev, avatar: dataUrl })),
                      });
                    }}
                  />
                </label>
                {profile.avatar && (
                  <button
                    type="button"
                    className="btn btn-secondary"
                    onClick={() => setProfile((prev) => ({ ...prev, avatar: '' }))}
                  >
                    Remove
                  </button>
                )}
              </div>
            </div>

            <div className="form-group">
              <label>Shared Encryption Passphrase</label>
              <div style={{ display: 'flex', alignItems: 'center', gap: 6 }}>
                <input
                  required
                  type={showSharedKey ? 'text' : 'password'}
                  value={profile.sharedKey}
                  onChange={(e) => setProfile({ ...profile, sharedKey: e.target.value })}
                />
                <button
                  type="button"
                  className="icon-btn"
                  title={showSharedKey ? 'Hide passphrase' : 'Show passphrase'}
                  onClick={() => setShowSharedKey((v) => !v)}
                >
                  {showSharedKey ? <EyeOff size={18} /> : <Eye size={18} />}
                </button>
              </div>
            </div>

            <div className="form-group">
              <label>LAN Server URL (leave blank in browser; required in APK/IPA)</label>
              <input
                placeholder="http://192.168.1.50:3000"
                value={profile.serverUrl}
                onChange={(e) => setProfile({ ...profile, serverUrl: e.target.value })}
              />
            </div>

            <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
              {profile.onboarded && (
                <button
                  type="button"
                  className="btn btn-secondary"
                  onClick={() => setShowOnboarding(false)}
                >
                  Cancel
                </button>
              )}
              <button type="submit" className="btn btn-primary">
                Save & Connect
              </button>
            </div>
          </form>
        </div>
      )}

      {/* Group Info Modal (Admin: photo, add/remove, delete; Members: exit) */}
      {showGroupInfo && activeGroup && (
        <div className="modal-backdrop" onClick={() => setShowGroupInfo(false)}>
          <div className="modal-card" onClick={(e) => e.stopPropagation()}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 14, marginBottom: 14 }}>
              <div className="avatar group" style={{ width: 58, height: 58 }}>
                {activeGroup.avatar ? (
                  <img src={activeGroup.avatar} alt={activeGroup.name} />
                ) : (
                  <Users size={24} />
                )}
              </div>
              <div style={{ flex: 1 }}>
                <h2 style={{ margin: 0 }}>{activeGroup.name}</h2>
                <div style={{ fontSize: 12.5, color: 'var(--text-secondary)' }}>
                  {activeGroup.memberIds.length} members
                </div>
              </div>
              {activeGroup.createdBy === profile.id && (
                <label className="btn btn-secondary" style={{ cursor: 'pointer', margin: 0 }}>
                  Photo
                  <input
                    type="file"
                    accept="image/*"
                    style={{ display: 'none' }}
                    onChange={(e) => {
                      const file = e.target.files?.[0];
                      if (!file) return;
                      openImageCropper(file, {
                        circular: true,
                        aspectRatio: 1,
                        onDone: (dataUrl) => {
                          wsClientRef.current?.send('group:update', {
                            groupId: activeGroup.id,
                            avatar: dataUrl,
                          });
                        },
                      });
                    }}
                  />
                </label>
              )}
            </div>

            <div className="section-label">Members</div>
            <div style={{ maxHeight: 190, overflowY: 'auto', marginBottom: 12 }}>
              {activeGroup.memberIds.map((mid) => {
                const isMe = mid === profile.id;
                const isAdmin = mid === activeGroup.createdBy;
                const memberName = isMe
                  ? `${profile.username} (You)`
                  : (userMap.get(mid)?.username || mid.slice(0, 8));
                return (
                  <div
                    key={mid}
                    style={{
                      display: 'flex',
                      alignItems: 'center',
                      justifyContent: 'space-between',
                      padding: '7px 4px',
                      borderBottom: '1px solid var(--border)',
                    }}
                  >
                    <span style={{ fontSize: 14 }}>
                      {memberName}{' '}
                      {isAdmin && (
                        <span style={{ fontSize: 11, color: '#25d366', fontWeight: 700 }}>
                          • Admin
                        </span>
                      )}
                    </span>
                    {activeGroup.createdBy === profile.id && !isMe && (
                      <button
                        type="button"
                        className="btn btn-secondary"
                        style={{ padding: '4px 10px', fontSize: 12, color: 'var(--danger)' }}
                        onClick={() => {
                          wsClientRef.current?.send('group:update', {
                            groupId: activeGroup.id,
                            removeMemberIds: [mid],
                          });
                        }}
                      >
                        Remove
                      </button>
                    )}
                  </div>
                );
              })}
            </div>

            {activeGroup.createdBy === profile.id && (
              <>
                <div className="section-label">Add Member</div>
                <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginBottom: 14 }}>
                  {users
                    .filter((u) => !activeGroup.memberIds.includes(u.id))
                    .map((u) => (
                      <button
                        key={u.id}
                        type="button"
                        className="btn btn-secondary"
                        style={{ padding: '5px 10px', fontSize: 12 }}
                        onClick={() => {
                          wsClientRef.current?.send('group:update', {
                            groupId: activeGroup.id,
                            addMemberIds: [u.id],
                          });
                        }}
                      >
                        + {u.username}
                      </button>
                    ))}
                </div>
              </>
            )}

            <div className="modal-actions" style={{ justifyContent: 'space-between' }}>
              <div style={{ display: 'flex', gap: 8 }}>
                <button
                  type="button"
                  className="btn btn-danger"
                  onClick={() => {
                    wsClientRef.current?.send('group:leave', { groupId: activeGroup.id });
                    setShowGroupInfo(false);
                  }}
                >
                  Exit Group
                </button>
                {activeGroup.createdBy === profile.id && (
                  <button
                    type="button"
                    className="btn btn-danger"
                    onClick={() => {
                      wsClientRef.current?.send('group:delete', { groupId: activeGroup.id });
                      setShowGroupInfo(false);
                    }}
                  >
                    Delete Group
                  </button>
                )}
              </div>
              <button
                type="button"
                className="btn btn-secondary"
                onClick={() => setShowGroupInfo(false)}
              >
                Close
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Interactive Image Cropper Modal */}
      {cropModal && (
        <div className="modal-backdrop" onClick={() => setCropModal(null)}>
          <div className="modal-card" onClick={(e) => e.stopPropagation()} style={{ textAlign: 'center' }}>
            <h2 style={{ marginTop: 0 }}>Crop Image</h2>
            <p className="modal-sub">Drag to reposition and use the slider to zoom.</p>
            <div
              style={{
                width: 240,
                height: Math.round(240 / (cropModal.aspectRatio || 1)),
                maxHeight: 340,
                margin: '0 auto 14px',
                overflow: 'hidden',
                position: 'relative',
                borderRadius: cropModal.circular ? '50%' : 12,
                border: '2px solid #25d366',
                background: '#000',
                cursor: 'grab',
                userSelect: 'none',
              }}
              onMouseDown={(e) => {
                cropDragRef.current = {
                  x: e.clientX - cropOffset.x,
                  y: e.clientY - cropOffset.y,
                };
              }}
              onMouseMove={(e) => {
                if (!cropDragRef.current) return;
                setCropOffset({
                  x: e.clientX - cropDragRef.current.x,
                  y: e.clientY - cropDragRef.current.y,
                });
              }}
              onMouseUp={() => {
                cropDragRef.current = null;
              }}
              onMouseLeave={() => {
                cropDragRef.current = null;
              }}
            >
              <img
                ref={cropImgRef}
                src={cropModal.src}
                alt="Crop"
                draggable={false}
                style={{
                  position: 'absolute',
                  top: '50%',
                  left: '50%',
                  minWidth: '100%',
                  minHeight: '100%',
                  transform: `translate(calc(-50% + ${cropOffset.x}px), calc(-50% + ${cropOffset.y}px)) scale(${cropZoom})`,
                  transformOrigin: 'center center',
                  pointerEvents: 'none',
                }}
              />
            </div>
            <input
              type="range"
              min="1"
              max="3"
              step="0.05"
              value={cropZoom}
              onChange={(e) => setCropZoom(Number(e.target.value))}
              style={{ width: '100%', marginBottom: 14, accentColor: '#25d366' }}
            />
            <div className="modal-actions">
              <button type="button" className="btn btn-secondary" onClick={() => setCropModal(null)}>
                Cancel
              </button>
              <button type="button" className="btn btn-primary" onClick={applyCrop}>
                Crop &amp; Save
              </button>
            </div>
          </div>
        </div>
      )}

      {/* New Chat / Peers Modal */}
      {showNewChatModal && (
        <div className="modal-backdrop" onClick={() => setShowNewChatModal(false)}>
          <div className="modal-card" onClick={(e) => e.stopPropagation()}>
            <h2>New Chat</h2>
            <p className="modal-sub">Select a peer on your LAN or create an encrypted group.</p>
            <div style={{ display: 'flex', flexDirection: 'column', gap: 6, maxHeight: 280, overflowY: 'auto' }}>
              <button
                type="button"
                className="chat-item"
                style={{ border: 'none', textAlign: 'left', width: '100%' }}
                onClick={() => {
                  setShowNewChatModal(false);
                  setShowGroupModal(true);
                }}
              >
                <div className="avatar group"><Users size={18} /></div>
                <div className="chat-item-meta">
                  <div className="chat-item-name">New Group</div>
                </div>
              </button>
              {users.map((u) => (
                <button
                  key={u.id}
                  type="button"
                  className="chat-item"
                  style={{ border: 'none', textAlign: 'left', width: '100%' }}
                  onClick={() => {
                    setShowNewChatModal(false);
                    setSidebarTab('chats');
                    setShowArchived(false);
                    setActiveChat({ type: 'direct', id: u.id });
                  }}
                >
                  <div className="avatar">
                    <AvatarContent avatar={u.avatar} name={u.username} />
                    <span className={`status-dot ${u.online ? 'online' : ''}`} />
                  </div>
                  <div className="chat-item-meta">
                    <div className="chat-item-name">{u.username}</div>
                    <div className="chat-item-preview">
                      {u.online ? 'Online on LAN' : 'Offline'}
                    </div>
                  </div>
                </button>
              ))}
            </div>
            <div className="modal-actions">
              <button type="button" className="btn btn-secondary" onClick={() => setShowNewChatModal(false)}>
                Close
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Chat List Context Menu (Archive / Delete) */}
      {chatContextMenu && (
        <div
          className="msg-context-menu"
          style={{
            top: Math.min(chatContextMenu.y, window.innerHeight - 120),
            left: Math.min(chatContextMenu.x, window.innerWidth - 210),
          }}
          onClick={(e) => e.stopPropagation()}
        >
          <button
            type="button"
            className="msg-context-item"
            onClick={() => toggleArchiveChat(chatContextMenu.chatId)}
          >
            <Archive size={16} />
            {archivedChats.includes(chatContextMenu.chatId) ? 'Unarchive chat' : 'Archive chat'}
          </button>
          <button
            type="button"
            className="msg-context-item"
            style={{ color: 'var(--danger)' }}
            onClick={() => deleteChatHistory(chatContextMenu.chatId)}
          >
            <Trash2 size={16} />
            Delete chat
          </button>
        </div>
      )}

      {/* New Group Modal */}
      {showGroupModal && (
        <div className="modal-backdrop" onClick={() => setShowGroupModal(false)}>
          <form
            className="modal-card"
            onClick={(e) => e.stopPropagation()}
            onSubmit={handleCreateGroup}
          >
            <h2>Create Group</h2>
            <p className="modal-sub">Select LAN peers to include in this encrypted group.</p>
            <div className="form-group">
              <label>Group Name</label>
              <input
                required
                placeholder="e.g. Home WiFi"
                value={groupName}
                onChange={(e) => setGroupName(e.target.value)}
              />
            </div>
            <div className="form-group">
              <label>Members</label>
              <div className="member-picker">
                {users.length === 0 && (
                  <div style={{ padding: 8, fontSize: 13, color: 'var(--text-secondary)' }}>
                    No peers available yet.
                  </div>
                )}
                {users.map((u) => (
                  <label key={u.id} className="member-option">
                    <input
                      type="checkbox"
                      checked={selectedMembers.includes(u.id)}
                      onChange={(e) =>
                        setSelectedMembers((prev) =>
                          e.target.checked ? [...prev, u.id] : prev.filter((id) => id !== u.id)
                        )
                      }
                    />
                    <span>{u.username}</span>
                    <span style={{ fontSize: 11, color: 'var(--text-secondary)' }}>
                      ({u.online ? 'online' : 'offline'})
                    </span>
                  </label>
                ))}
              </div>
            </div>
            <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
              <button
                type="button"
                className="btn btn-secondary"
                onClick={() => setShowGroupModal(false)}
              >
                Cancel
              </button>
              <button type="submit" className="btn btn-primary">
                Create Group
              </button>
            </div>
          </form>
        </div>
      )}

      {/* Poll / Contact / Event Modal */}
      {richModal && (
        <div className="modal-backdrop" onClick={() => setRichModal(null)}>
          <form
            className="modal-card"
            onClick={(e) => e.stopPropagation()}
            onSubmit={async (e) => {
              e.preventDefault();
              if (richModal === 'poll') {
                const opts = pollOptions
                  .split(',')
                  .map((s) => s.trim())
                  .filter(Boolean);
                if (!pollQuestion.trim() || opts.length < 2) return;
                await sendEncryptedContent(
                  JSON.stringify({
                    __lmType: 'poll',
                    pollId: crypto.randomUUID(),
                    question: pollQuestion.trim(),
                    options: opts,
                  })
                );
                setPollQuestion('');
              } else if (richModal === 'contact') {
                if (!contactName.trim()) return;
                await sendEncryptedContent(
                  JSON.stringify({
                    __lmType: 'contact',
                    name: contactName.trim(),
                    phone: contactPhone.trim() || 'LAN Peer',
                  })
                );
                setContactName('');
                setContactPhone('');
              } else if (richModal === 'event') {
                if (!eventTitle.trim()) return;
                await sendEncryptedContent(
                  JSON.stringify({
                    __lmType: 'event',
                    title: eventTitle.trim(),
                    when: eventWhen.trim() || 'Today',
                    where: eventWhere.trim(),
                  })
                );
                setEventTitle('');
                setEventWhen('');
                setEventWhere('');
              }
              setRichModal(null);
            }}
          >
            <h2>
              {richModal === 'poll'
                ? 'Create Poll'
                : richModal === 'contact'
                  ? 'Share Contact'
                  : 'Create Event'}
            </h2>
            {richModal === 'poll' && (
              <>
                <div className="form-group">
                  <label>Question</label>
                  <input required value={pollQuestion} onChange={(e) => setPollQuestion(e.target.value)} />
                </div>
                <div className="form-group">
                  <label>Options (comma separated)</label>
                  <input required value={pollOptions} onChange={(e) => setPollOptions(e.target.value)} />
                </div>
              </>
            )}
            {richModal === 'contact' && (
              <>
                <div className="form-group">
                  <label>Contact Name</label>
                  <input required value={contactName} onChange={(e) => setContactName(e.target.value)} />
                </div>
                <div className="form-group">
                  <label>Phone or UUID</label>
                  <input value={contactPhone} onChange={(e) => setContactPhone(e.target.value)} />
                </div>
              </>
            )}
            {richModal === 'event' && (
              <>
                <div className="form-group">
                  <label>Event Title</label>
                  <input required value={eventTitle} onChange={(e) => setEventTitle(e.target.value)} />
                </div>
                <div className="form-group">
                  <label>Date & Time</label>
                  <input value={eventWhen} onChange={(e) => setEventWhen(e.target.value)} placeholder="e.g. Tomorrow 6:00 PM" />
                </div>
                <div className="form-group">
                  <label>Location (optional)</label>
                  <input value={eventWhere} onChange={(e) => setEventWhere(e.target.value)} />
                </div>
              </>
            )}
            <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
              <button type="button" className="btn btn-secondary" onClick={() => setRichModal(null)}>
                Cancel
              </button>
              <button type="submit" className="btn btn-primary">
                Send
              </button>
            </div>
          </form>
        </div>
      )}

      {contextMenu && (
        <div
          className="msg-context-menu"
          style={{ left: contextMenu.x, top: contextMenu.y }}
          onClick={(e) => e.stopPropagation()}
        >
          <button
            type="button"
            className="msg-context-item"
            onClick={() => {
              setReplyingTo(contextMenu.msg);
              setContextMenu(null);
            }}
          >
            <Reply size={15} /> Reply
          </button>
          {contextMenu.msg.kind === 'text' && (
            <button
              type="button"
              className="msg-context-item"
              onClick={() => {
                setForwardingMsg(contextMenu.msg);
                setContextMenu(null);
              }}
            >
              <Forward size={15} /> Forward
            </button>
          )}
          {contextMenu.msg.kind === 'text' &&
            contextMenu.rich?.__lmType !== 'photo' &&
            contextMenu.rich?.__lmType !== 'document' && (
              <button
                type="button"
                className="msg-context-item"
                onClick={() => {
                  navigator.clipboard?.writeText(extractCopyText(contextMenu.msg, contextMenu.rich));
                  setContextMenu(null);
                }}
              >
                <Copy size={15} /> Copy
              </button>
            )}
          <button
            type="button"
            className="msg-context-item"
            onClick={() => {
              const id = contextMenu.msg.msgId;
              setStarredIds((prev) => ({ ...prev, [id]: !prev[id] }));
              setContextMenu(null);
            }}
          >
            <Star size={15} color="#f59e0b" /> {starredIds[contextMenu.msg.msgId] ? 'Unstar' : 'Star'}
          </button>
          {contextMenu.isOut && Date.now() - contextMenu.msg.timestamp <= 15 * 60 * 1000 && (
            <button
              type="button"
              className="msg-context-item danger"
              onClick={async () => {
                const targetId = contextMenu.msg.msgId;
                setContextMenu(null);
                await sendEncryptedContent(
                  JSON.stringify({ __lmType: 'delete_msg', targetMsgId: targetId }),
                  { saveLocally: false }
                );
                await deleteMessageById(targetId);
                setMessages((prev) => prev.filter((x) => x.msgId !== targetId));
              }}
            >
              <Trash2 size={15} /> Delete for everyone
            </button>
          )}
          <button
            type="button"
            className="msg-context-item danger"
            onClick={async () => {
              const targetId = contextMenu.msg.msgId;
              setContextMenu(null);
              await deleteMessageById(targetId);
              setMessages((prev) => prev.filter((x) => x.msgId !== targetId));
            }}
          >
            <Trash2 size={15} /> Delete for me
          </button>
        </div>
      )}

      {forwardingMsg && (
        <div className="modal-backdrop" onClick={() => setForwardingMsg(null)}>
          <div className="modal-card" onClick={(e) => e.stopPropagation()}>
            <h2>Forward to...</h2>
            <div className="member-picker" style={{ maxHeight: 280 }}>
              {groups.map((g) => (
                <div
                  key={g.id}
                  className="member-option"
                  onClick={async () => {
                    const encrypted = await encryptText(forwardingMsg.text, profile.sharedKey);
                    const msgId = crypto.randomUUID();
                    const timestamp = Date.now();
                    wsClientRef.current?.send('chat:message', {
                      msgId,
                      recipientId: null,
                      groupId: g.id,
                      ...encrypted,
                      timestamp,
                    });
                    const rec = {
                      msgId,
                      chatId: `group:${g.id}`,
                      senderId: profile.id,
                      recipientId: null,
                      groupId: g.id,
                      kind: 'text',
                      text: forwardingMsg.text,
                      timestamp,
                    };
                    await saveMessage(rec);
                    setMessages((prev) => [...prev, rec]);
                    setForwardingMsg(null);
                  }}
                >
                  <Users size={16} /> <span>{g.name}</span>
                </div>
              ))}
              {users.map((u) => (
                <div
                  key={u.id}
                  className="member-option"
                  onClick={async () => {
                    const encrypted = await encryptText(forwardingMsg.text, profile.sharedKey);
                    const msgId = crypto.randomUUID();
                    const timestamp = Date.now();
                    wsClientRef.current?.send('chat:message', {
                      msgId,
                      recipientId: u.id,
                      groupId: null,
                      ...encrypted,
                      timestamp,
                    });
                    const rec = {
                      msgId,
                      chatId: `direct:${u.id}`,
                      senderId: profile.id,
                      recipientId: u.id,
                      groupId: null,
                      kind: 'text',
                      text: forwardingMsg.text,
                      timestamp,
                    };
                    await saveMessage(rec);
                    setMessages((prev) => [...prev, rec]);
                    setForwardingMsg(null);
                  }}
                >
                  <span>{u.username}</span>
                </div>
              ))}
            </div>
            <div style={{ display: 'flex', justifyContent: 'flex-end', marginTop: 12 }}>
              <button type="button" className="btn btn-secondary" onClick={() => setForwardingMsg(null)}>
                Cancel
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Discovery Modal */}
      {showDiscovery && (
        <div className="modal-backdrop" onClick={() => setShowDiscovery(false)}>
          <div className="modal-card" onClick={(e) => e.stopPropagation()}>
            <h2>LAN Discovery</h2>
            <p className="modal-sub">
              Open one of these URLs on other devices on the same WiFi/LAN, or enter it in the
              APK/IPA settings.
            </p>
            {discoveryData ? (
              <div style={{ fontSize: 13 }}>
                <div style={{ marginBottom: 10 }}>
                  <strong>Host:</strong> {discoveryData.hostname} (port {discoveryData.port})
                </div>
                <div style={{ marginBottom: 10 }}>
                  <strong>LAN URLs:</strong>
                  <ul style={{ margin: '6px 0', paddingLeft: 18 }}>
                    {(discoveryData.urls || []).map((u) => (
                      <li key={u}>
                        <code>{u}</code>
                      </li>
                    ))}
                  </ul>
                </div>
                <div>
                  <strong>mDNS Discovered Services:</strong>
                  <ul style={{ margin: '6px 0', paddingLeft: 18 }}>
                    {(discoveryData.discoveredServices || []).map((s, idx) => (
                      <li key={idx}>
                        {s.name} ({(s.addresses || []).join(', ')}:{s.port})
                      </li>
                    ))}
                  </ul>
                </div>
              </div>
            ) : (
              <p style={{ fontSize: 13, color: 'var(--text-secondary)' }}>
                Unable to reach /api/discovery.
              </p>
            )}
            <div style={{ display: 'flex', justifyContent: 'flex-end', marginTop: 14 }}>
              <button className="btn btn-primary" onClick={() => setShowDiscovery(false)}>
                Close
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

