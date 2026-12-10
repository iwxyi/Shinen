import 'package:flutter/material.dart';

abstract final class AppMotion {
  static const response = Duration(milliseconds: 160);
  static const page = Duration(milliseconds: 240);
  static const expand = Duration(milliseconds: 280);
  static const collapse = Duration(milliseconds: 220);

  static const settle = Curves.easeOutCubic;
  static const transform = Curves.easeInOutCubic;

  static Duration duration(BuildContext context, Duration standard) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : standard;
}
