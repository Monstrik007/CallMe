# Настройка для запуска на macOS

## Проблема
Для запуска Flutter приложений на macOS требуется полный Xcode, а не только Command Line Tools.

## Решение 1: Установка Xcode (для macOS/iOS разработки)

1. **Установите Xcode из App Store:**
   - Откройте App Store
   - Найдите "Xcode"
   - Установите (размер ~15GB, займет время)

2. **После установки выполните в терминале:**
   ```bash
   sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -runFirstLaunch
   ```

3. **Установите CocoaPods (для iOS/macOS зависимостей):**
   ```bash
   sudo gem install cocoapods
   ```

4. **Проверьте установку:**
   ```bash
   flutter doctor
   ```

5. **Запустите приложение:**
   ```bash
   cd flutter_app
   flutter run
   ```

## Решение 2: Запуск на Android эмуляторе

1. **Установите Android Studio:**
   - Скачайте с https://developer.android.com/studio
   - Установите и запустите
   - При первом запуске установите Android SDK

2. **Создайте Android эмулятор:**
   - Откройте Android Studio
   - Tools → Device Manager → Create Device
   - Выберите устройство и образ системы

3. **Запустите приложение:**
   ```bash
   cd flutter_app
   flutter run
   ```
   Flutter автоматически обнаружит эмулятор

## Решение 3: Запуск в веб-браузере (для тестирования UI)

⚠️ **Внимание:** WebRTC может работать ограниченно в веб-версии

1. **Установите Chrome** (если еще не установлен)

2. **Запустите в Chrome:**
   ```bash
   cd flutter_app
   flutter run -d chrome
   ```

## Решение 4: Запуск на физическом устройстве

### iOS устройство:
1. Установите Xcode (см. Решение 1)
2. Подключите iPhone/iPad
3. Разрешите разработку на устройстве
4. Запустите: `flutter run`

### Android устройство:
1. Включите режим разработчика на устройстве
2. Включите USB отладку
3. Подключите устройство
4. Запустите: `flutter run`

## Рекомендация

Для полноценной разработки мессенджера с видеозвонками рекомендуется:
- **Установить Xcode** для тестирования на macOS/iOS
- **Установить Android Studio** для тестирования на Android
- Это позволит протестировать приложение на всех платформах


