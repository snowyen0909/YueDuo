/// App 名稱與版本：發版時改這裡和 pubspec.yaml 的 version。
const appName = '閱多';
const appEnglishName = 'YueDuo';
const appVersion = '1.1.0-beta.12';

/// GitHub Actions 打包時以 --dart-define=BUILD_NUMBER=（run number） 帶入
const appBuild = String.fromEnvironment('BUILD_NUMBER', defaultValue: 'dev');
