// cspell:ignore BAAAAA
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The fake household emoji (#5366) the chat entries share: an orange square
/// and a blue one, each a single pixel drawn large.
final Map<String, ImageProvider> galleryHouseholdEmoji = {
  'grandma-ann': MemoryImage(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGN41qMBAAP2AZ'
      'tqCxLkAAAAAElFTkSuQmCC',
    ),
  ),
  'our-dog': MemoryImage(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMwqrgDAAJmAY'
      'eNAd3BAAAAAElFTkSuQmCC',
    ),
  ),
};

/// The fake channels the chat entries share: two open, one private with
/// unread messages, one of which mentions the reader, and a private
/// conversation with one person.
const List<ChatChannelItem> galleryChatChannels = [
  ChatChannelItem(id: 'general', name: 'general'),
  ChatChannelItem(
    id: 'family',
    name: 'family',
    isPrivate: true,
    unreadCount: 3,
    mentionCount: 1,
  ),
  ChatChannelItem(id: 'book-club', name: 'book-club'),
  ChatChannelItem(
    id: 'dm-bob',
    name: 'bob',
    isPrivate: true,
    isDirect: true,
    isOnline: true,
  ),
];

/// The fake members the chat entries share: an owner, a group of members, a
/// viewer, and a delegated manager with a custom set.
final List<ChatMemberItem> galleryChatMembers = [
  ChatMemberItem(
    id: 'ada',
    name: 'Ada Lovelace',
    permissions: ChatPermissionPreset.owner.permissions,
    isOnline: true,
  ),
  ChatMemberItem(
    id: 'family',
    name: 'Family',
    isGroup: true,
    permissions: ChatPermissionPreset.member.permissions,
    members: const [
      ChatMemberItem(id: 'bob', name: 'Bob Byron', isOnline: true),
      ChatMemberItem(id: 'cy', name: 'Cy'),
    ],
  ),
  ChatMemberItem(
    id: 'dee',
    name: 'Dee',
    permissions: ChatPermissionPreset.viewer.permissions,
  ),
  const ChatMemberItem(
    id: 'eve',
    name: 'Eve',
    permissions: {ChatPermission.manageMembers},
  ),
];

/// The signed-in account in the chat entries, which wrote some of
/// [galleryChatMessages].
const String galleryChatUserId = 'bob';

/// A fake open poll, answered by three people, for the poll entries.
const ChatPollItem galleryPoll = ChatPollItem(
  prompt: 'Which weekend works for the cabin?',
  options: ['Nov 8', 'Nov 15', 'Nov 22'],
  counts: [2, 1, 0],
  responseCount: 3,
  allowChange: true,
);

/// Messages written in Markdown (#4408), newest first: emphasis, a mention,
/// a code block, a quote, a list, a link, and what stays as typed.
final List<ChatMessageItem> galleryChatFormattedMessages = [
  ChatMessageItem(
    id: 'f4',
    authorId: 'bob',
    authorName: 'Bob',
    sentAt: DateTime(2026, 9, 24, 10, 6),
    body:
        '# Not a heading\n![not an image](https://example.com/pixel.png)\n'
        r'\*not italic\*',
  ),
  ChatMessageItem(
    id: 'f3',
    authorId: 'eve',
    authorName: 'Eve',
    sentAt: DateTime(2026, 9, 24, 10, 4),
    body:
        '> Trail closes at dusk\n\nSo bring:\n- a **headlamp**\n- water\n\n'
        'Map: [park site](https://example.com/trails)',
  ),
  ChatMessageItem(
    id: 'f2',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 24, 10, 2),
    body:
        'The Wi-Fi, @bob:\n```\nssid: cabin-guest\npass: correct horse battery '
        'staple and a much longer line that scrolls\n```',
  ),
  ChatMessageItem(
    id: 'f1',
    authorId: 'bob',
    authorName: 'Bob',
    sentAt: DateTime(2026, 9, 24, 10),
    body: '**Lunch** at _noon_? ~~11~~ Run `make check` first.',
  ),
];

/// The fake messages the chat entries share, newest first: two days, a poll,
/// a run from one author, a system line, an unverified one, a message waiting
/// for its key, a deleted one, one with reactions, one with a side
/// conversation, and a forwarded copy.
final List<ChatMessageItem> galleryChatMessages = [
  ChatMessageItem(
    id: 'm11',
    authorId: 'eve',
    authorName: 'Eve',
    sentAt: DateTime(2026, 9, 24, 9, 55),
    body: 'Trail closes at dusk this weekend.',
    isForwarded: true,
  ),
  ChatMessageItem(
    id: 'm10',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 24, 9, 50),
    body: 'The cabin from the trail.',
    attachments: const [
      ChatAttachmentItem(
        id: 'cabin',
        name: 'cabin.jpg',
        mime: 'image/jpeg',
        size: 240 * 1024,
        kind: ChatAttachmentKind.image,
        width: 1200,
        height: 900,
      ),
      ChatAttachmentItem(
        id: 'clip',
        name: 'walk.mp4',
        mime: 'video/mp4',
        size: 12 * 1024 * 1024,
        kind: ChatAttachmentKind.video,
        width: 225,
        height: 400,
      ),
      ChatAttachmentItem(
        id: 'note',
        name: 'directions.pdf',
        mime: 'application/pdf',
        size: 80 * 1024,
        kind: ChatAttachmentKind.file,
      ),
    ],
  ),
  ChatMessageItem(
    id: 'm9',
    authorId: 'bob',
    authorName: 'Bob Byron',
    sentAt: DateTime(2026, 9, 24, 9, 40),
    kind: ChatMessageKind.poll,
    poll: galleryPoll,
  ),
  ChatMessageItem(
    id: 'm8',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 24, 9, 30),
    kind: ChatMessageKind.deleted,
  ),
  ChatMessageItem(
    id: 'm7',
    authorId: 'bob',
    authorName: 'Bob Byron',
    sentAt: DateTime(2026, 9, 24, 9, 12),
    kind: ChatMessageKind.waitingForKey,
  ),
  ChatMessageItem(
    id: 'm6',
    authorId: 'bob',
    authorName: 'Bob Byron',
    sentAt: DateTime(2026, 9, 24, 9, 10),
    body:
        'Morning @everyone! Is anyone bringing the projector? The manual is at '
        'https://example.com/projector/manual (page 4), or www.example.org.',
    branch: ChatBranchItem(
      replyCount: 3,
      lastReplyAt: DateTime(2026, 9, 24, 9, 45),
    ),
  ),
  ChatMessageItem(
    id: 'm5v',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 24, 9, 6),
    body: 'Ada Lovelace is in voice',
    isInVoice: true,
  ),
  ChatMessageItem(
    id: 'm5',
    authorId: 'eve',
    authorName: 'Eve',
    sentAt: DateTime(2026, 9, 24, 9, 5),
    kind: ChatMessageKind.system,
    body: 'Eve joined the channel',
    isUnverified: true,
  ),
  ChatMessageItem(
    id: 'm4',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 24, 9),
    kind: ChatMessageKind.system,
    body: 'Ada made a new key for this channel',
    isEncryptionEvent: true,
  ),
  ChatMessageItem(
    id: 'm3',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 23, 20, 2),
    body: 'I will bring the snacks, and the dog :our-dog:',
    reactions: const [
      ChatReactionItem(emoji: '🎉', count: 2, reactedByMe: true),
      ChatReactionItem(emoji: '👍', count: 1),
      ChatReactionItem(emoji: ':our-dog:', count: 1),
    ],
  ),
  ChatMessageItem(
    id: 'm2',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 23, 20, 1),
    body: 'Book club is at mine on Thursday, @bob.',
  ),
  ChatMessageItem(
    id: 'm1',
    authorId: 'bob',
    authorName: 'Bob Byron',
    sentAt: DateTime(2026, 9, 23, 19, 55),
    body: 'Where are we meeting this week?',
  ),
];

/// The replies in the side conversation branched from the projector message,
/// newest first.
final List<ChatMessageItem> galleryBranchReplies = [
  ChatMessageItem(
    id: 'r3',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 24, 9, 45),
    body: 'Perfect, thanks!',
  ),
  ChatMessageItem(
    id: 'r2',
    authorId: 'eve',
    authorName: 'Eve',
    sentAt: DateTime(2026, 9, 24, 9, 30),
    body: 'I have a spare HDMI cable too.',
  ),
  ChatMessageItem(
    id: 'r1',
    authorId: 'ada',
    authorName: 'Ada Lovelace',
    sentAt: DateTime(2026, 9, 24, 9, 20),
    body: "I'll bring mine.",
  ),
];

/// Someone in a voice room who is not talking.
const galleryRoomListener = ChatRoomPersonItem(id: 'bob', name: 'Bob');

/// A voice room with someone talking and someone who cannot be heard.
const galleryRoomPeople = [
  ChatRoomPersonItem(id: 'ada', name: 'Ada', isTalking: true),
  ChatRoomPersonItem(
    id: 'sam',
    name: 'Sam',
    unplayableReason:
        "Sam's identity changed. Compare safety numbers to hear them again.",
  ),
  galleryRoomListener,
  ChatRoomPersonItem(id: 'carol', name: 'Carol'),
];
