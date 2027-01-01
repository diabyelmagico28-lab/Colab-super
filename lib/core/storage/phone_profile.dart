import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

enum PhoneProfile {
  one,
  two,
  three,
  four,
  five;

  int get number => index + 1;
  String key(String original) => this == one ? original : 'p$number.$original';
  Directory directory(Directory base) =>
      this == one ? base : Directory('${base.path}/profiles/$number');
  Future<Directory> documents() async =>
      directory(await getApplicationDocumentsDirectory())
          .create(recursive: true);
}

/// One immutable owner per mounted workspace. No process-global current user.
class ProfileScope extends InheritedWidget {
  const ProfileScope(
      {super.key,
      required this.owner,
      required this.leave,
      required super.child});
  final PhoneProfile owner;
  final VoidCallback leave;
  static ProfileScope? maybe(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ProfileScope>();
  static PhoneProfile read(BuildContext context) =>
      maybe(context)?.owner ?? PhoneProfile.one;
  @override
  bool updateShouldNotify(ProfileScope oldWidget) => owner != oldWidget.owner;
}
