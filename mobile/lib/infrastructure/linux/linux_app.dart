import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/linux/linux_path_provider.dart';

void initLinuxApp() {
  if (!CurrentPlatform.isLinux) {
    return;
  }
  registerLinuxPathProvider();
}
