import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/linux/linux_map_platform.dart';
import 'package:immich_mobile/infrastructure/linux/linux_path_provider.dart';
import 'package:immich_mobile/infrastructure/linux/linux_share.dart';
import 'package:immich_mobile/infrastructure/linux/linux_web_auth.dart';
import 'package:media_kit/media_kit.dart';

void initLinuxApp() {
  if (!CurrentPlatform.isLinux) {
    return;
  }
  registerLinuxPathProvider();
  MediaKit.ensureInitialized();
  LinuxMapLibrePlatform.register();
  LinuxSharePlatform.register();
  LinuxWebAuth.register();
}
