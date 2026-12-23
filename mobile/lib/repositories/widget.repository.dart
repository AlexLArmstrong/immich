import 'package:home_widget/home_widget.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';

final widgetRepositoryProvider = Provider((_) => const WidgetRepository());

class WidgetRepository {
  const WidgetRepository();

  static bool get _isSupported => !CurrentPlatform.isLinux;

  Future<void> saveData(String key, String value) async {
    if (!_isSupported) {
      return;
    }
    await HomeWidget.saveWidgetData<String>(key, value);
  }

  Future<void> refresh(String iosName, String androidName) async {
    if (!_isSupported) {
      return;
    }
    await HomeWidget.updateWidget(iOSName: iosName, qualifiedAndroidName: androidName);
  }

  Future<void> setAppGroupId() async {
    if (!_isSupported) {
      return;
    }
    await HomeWidget.setAppGroupId(await networkApi.getAppGroupId());
  }
}
