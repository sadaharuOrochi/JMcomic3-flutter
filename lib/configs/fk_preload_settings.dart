import 'package:jmcomic3/basic/methods.dart';
import 'package:jmcomic3/configs/int_property.dart';

import '../basic/log.dart';

const _pagesKey = 'fkPreloadPages';
const _intervalKey = 'fkPreloadIntervalSeconds';
const _retryIntervalKey = 'fkPreloadRetryIntervalSeconds';
const _imageConcurrencyKey = 'fkPreloadImageConcurrency';
const _imageRetriesKey = 'fkPreloadImageRetries';

const int defaultFkPreloadPages = 20;
const int defaultFkPreloadIntervalSeconds = 10;
const int defaultFkPreloadRetryIntervalSeconds = 3;
const int defaultFkPreloadImageConcurrency = 4;
const int defaultFkPreloadImageRetries = 1;

int _pages = defaultFkPreloadPages;
int _intervalSeconds = defaultFkPreloadIntervalSeconds;
int _retryIntervalSeconds = defaultFkPreloadRetryIntervalSeconds;
int _imageConcurrency = defaultFkPreloadImageConcurrency;
int _imageRetries = defaultFkPreloadImageRetries;

Future<void> initFkPreloadSettings() async {
  try {
    _pages = parseBoundedIntPropertyValue(
      await methods.loadProperty(_pagesKey),
      fallback: defaultFkPreloadPages,
      min: 1,
      max: 100,
    );
    _intervalSeconds = parseBoundedIntPropertyValue(
      await methods.loadProperty(_intervalKey),
      fallback: defaultFkPreloadIntervalSeconds,
      min: 1,
      max: 300,
    );
    _retryIntervalSeconds = parseBoundedIntPropertyValue(
      await methods.loadProperty(_retryIntervalKey),
      fallback: defaultFkPreloadRetryIntervalSeconds,
      min: 1,
      max: 300,
    );
    _imageConcurrency = parseBoundedIntPropertyValue(
      await methods.loadProperty(_imageConcurrencyKey),
      fallback: defaultFkPreloadImageConcurrency,
      min: 1,
      max: 16,
    );
    _imageRetries = parseBoundedIntPropertyValue(
      await methods.loadProperty(_imageRetriesKey),
      fallback: defaultFkPreloadImageRetries,
      min: 0,
      max: 5,
    );
  } catch (e) {
    debugPrient('initFkPreloadSettings failed: $e');
  }
}

int currentFkPreloadPages() => _pages;

int currentFkPreloadIntervalSeconds() => _intervalSeconds;

int currentFkPreloadRetryIntervalSeconds() => _retryIntervalSeconds;

int currentFkPreloadImageConcurrency() => _imageConcurrency;

int currentFkPreloadImageRetries() => _imageRetries;

Future<void> setFkPreloadPages(int value) async {
  _pages = value.clamp(1, 100);
  await methods.saveProperty(_pagesKey, '$_pages');
}

Future<void> setFkPreloadIntervalSeconds(int value) async {
  _intervalSeconds = value.clamp(1, 300);
  await methods.saveProperty(_intervalKey, '$_intervalSeconds');
}

Future<void> setFkPreloadRetryIntervalSeconds(int value) async {
  _retryIntervalSeconds = value.clamp(1, 300);
  await methods.saveProperty(_retryIntervalKey, '$_retryIntervalSeconds');
}

Future<void> setFkPreloadImageConcurrency(int value) async {
  _imageConcurrency = value.clamp(1, 16);
  await methods.saveProperty(_imageConcurrencyKey, '$_imageConcurrency');
}

Future<void> setFkPreloadImageRetries(int value) async {
  _imageRetries = value.clamp(0, 5);
  await methods.saveProperty(_imageRetriesKey, '$_imageRetries');
}
