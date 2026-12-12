import 'package:flutter/material.dart';

import 'app.dart';
import 'core/controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = DropDeckController()..init();
  runApp(DropDeckApp(controller: controller));
}
