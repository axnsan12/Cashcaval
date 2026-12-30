import 'package:budget/struct/userFolders.dart';

// The folders of a phone that keeps what is saved to them in memory.
class FakeUserFolders implements UserFolders {
  // Whether the app can write to Downloads.
  bool hasDownloads = true;
  // What the user picks, one folder for each time that the picker opens. After the last one, they close it.
  final List<UserFolder> picks = [];
  // The names of folders that the picker offers and Android then refuses.
  final Set<String> refused = {};
  // The names of folders in which writing a file fails.
  final Set<String> broken = {};

  int asked = 0;
  // The files by where they are.
  final Map<String, List<int>> files = {};

  static UserFolder folder(String name) =>
      UserFolder.picked(Uri.parse("content://folders/tree/${Uri.encodeComponent(name)}"), name);

  @override
  Future<bool> canWriteToDownloads() async => hasDownloads;

  @override
  Future<UserFolder?> pick() async {
    asked++;
    if (picks.isEmpty) return null;
    UserFolder picked = picks.removeAt(0);
    if (refused.contains(picked.name)) throw FolderNotWritable(picked.name);
    return picked;
  }

  @override
  Future<String> write(UserFolder folder, {required String fileName, required List<int> bytes}) async {
    if (broken.contains(folder.name)) throw Exception("The folder is gone");
    String place = "${folder.name}/$fileName";
    files[place] = bytes;
    return place;
  }
}
