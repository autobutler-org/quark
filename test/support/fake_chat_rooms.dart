import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_room.dart';
import 'package:quark/services/chat_room_device.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The app's voice rooms (#5939) with everything set by the test. [calls]
/// notes what the widgets asked for.
class FakeChatRooms extends ChangeNotifier implements ChatRoomController {
  FakeChatRooms({this.enabled = true});

  @override
  final bool enabled;
  @override
  bool get isOffered => enabled;
  @override
  String? unavailableReason;
  @override
  ChatRoomPhase phase = ChatRoomPhase.out;
  @override
  bool get isIn => phase != ChatRoomPhase.out;
  @override
  int? channelId;
  @override
  String title = '';
  @override
  bool canTalk = true;
  @override
  bool isMuted = false;
  @override
  List<String> talkingNames = const [];
  @override
  List<ChatRoomMicrophone> microphones = const [];
  @override
  String? microphoneId;
  @override
  bool offersCamera = false;
  @override
  bool isCameraOn = false;
  @override
  List<ChatRoomCamera> cameras = const [];
  @override
  String? cameraId;
  @override
  bool get canFlipCamera => cameras.contains(ChatRoomCamera.back);
  @override
  List<ChatRoomPictureItem> pictures = const [];
  @override
  ChatRoomPictureItem? windowPicture;

  @override
  List<ChatRoomOutput> outputs = const [ChatRoomOutput.speaker];
  @override
  ChatRoomOutput output = ChatRoomOutput.speaker;

  final Map<int, List<ChatRoomPersonItem>> inRoom = {};
  final Set<int> full = {};
  final List<String> calls = [];
  int microphoneRefreshes = 0;

  @override
  Future<void> refreshMicrophones() async {
    microphoneRefreshes++;
  }

  void change(VoidCallback update) {
    update();
    notifyListeners();
  }

  @override
  Map<int, List<int>> get rooms => {
    for (final MapEntry(:key, :value) in inRoom.entries)
      key: [for (final p in value) int.parse(p.id)],
  };

  @override
  List<ChatRoomPersonItem> personItems(int channelId) =>
      inRoom[channelId] ?? const [];

  @override
  bool isFull(int channelId) => full.contains(channelId);

  @override
  String nameOf(int userId) => 'user $userId';

  @override
  int? avatarVersionOf(int userId) => null;

  @override
  Future<void> join(ChatChannel channel, {required String title}) async =>
      calls.add('join ${channel.id} $title');

  @override
  Future<void> leave() async => calls.add('leave');

  /// What [remove] throws, when set.
  Object? removeFails;

  @override
  Future<ChatRoomMember?> stayOf(int channelId, int userId) async =>
      ChatRoomMember(
        userId: userId,
        joinId: Uint8List(16),
        announcement: Uint8List(0),
      );

  @override
  Future<void> remove(int channelId, ChatRoomMember member) async {
    calls.add('remove $channelId ${member.userId}');
    if (removeFails case final e?) throw e;
  }

  @override
  Future<void> setMuted(bool muted) async => calls.add('muted $muted');

  @override
  Future<void> chooseMicrophone(String? id) async =>
      calls.add('microphone $id');

  @override
  Future<void> setCameraOn(bool on) async => calls.add('camera $on');

  @override
  Future<void> chooseCamera(String id) async => calls.add('camera $id');

  @override
  Future<void> flipCamera() async => calls.add('flip');

  @override
  void closeWindow() => calls.add('close window');

  @override
  void setShownInChannel(Object view, {required bool isShown}) {
    if (isShown != isShownInChannel) calls.add('shown $isShown');
    isShownInChannel = isShown;
  }

  /// What [setShownInChannel] was last told.
  bool isShownInChannel = false;

  @override
  Widget? pictureOf(int userId) =>
      SizedBox.expand(key: ValueKey('video_$userId'));

  @override
  void setOutput(ChatRoomOutput output) => calls.add('output ${output.name}');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
