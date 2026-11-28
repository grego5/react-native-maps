const {
  withAppDelegate,
  withInfoPlist,
  withPodfile,
} = require('@expo/config-plugins');
const {
  mergeContents,
  removeContents,
} = require('@expo/config-plugins/build/utils/generateCode');

const PACKAGE_NAME = require('./package.json').name;
const POD_TAG = 'grego5-maps-google-pod';
const IMPORT_TAG = 'grego5-maps-google-import';
const INIT_TAG = 'grego5-maps-google-init';
const LEGACY_POD_TAG = 'react-native-maps-google-pod';
const LEGACY_IMPORT_TAG = 'react-native-maps-google-import';
const LEGACY_INIT_TAG = 'react-native-maps-google-init';

const MATCH_INIT =
  /\bsuper\.application\(\w+?, didFinishLaunchingWithOptions: \w+?\)/g;

function merge(src, tag, newSrc, anchor, comment, file) {
  try {
    return mergeContents({tag, src, newSrc, anchor, offset: 0, comment})
      .contents;
  } catch (error) {
    if (error.code === 'ERR_NO_MATCH') {
      throw new Error(
        `react-native-maps: cannot find ${anchor} in the project's ${file}.`,
      );
    }
    throw error;
  }
}

function remove(src, tags) {
  return tags.reduce(
    (contents, tag) => removeContents({src: contents, tag}).contents,
    src,
  );
}

const withGoogleMapsPod = (config, enabled) =>
  withPodfile(config, mod => {
    const src = remove(mod.modResults.contents, [LEGACY_POD_TAG]);
    mod.modResults.contents = enabled
      ? merge(
          src,
          POD_TAG,
          `  pod 'ReactNativeMaps/Google', :path => File.dirname(\`node --print "(() => { try { return require.resolve('${PACKAGE_NAME}/package.json'); } catch { return require.resolve('react-native-maps/package.json'); } })()"\`)`,
          /use_native_modules/,
          '#',
          'Podfile',
        )
      : remove(src, [POD_TAG]);
    return mod;
  });

const withGoogleMapsAppDelegate = (config, enabled) =>
  withAppDelegate(config, mod => {
    const src = remove(mod.modResults.contents, [LEGACY_IMPORT_TAG, LEGACY_INIT_TAG]);
    if (!enabled) {
      mod.modResults.contents = remove(src, [IMPORT_TAG, INIT_TAG]);
      return mod;
    }
    if (mod.modResults.language !== 'swift') {
      throw new Error(
        `react-native-maps: the Google Maps setup supports a Swift AppDelegate, not ${mod.modResults.language}.`,
      );
    }
    const withImport = merge(
      src,
      IMPORT_TAG,
      ['#if canImport(GoogleMaps)', 'import GoogleMaps', '#endif'].join('\n'),
      /(@main|@UIApplicationMain)/,
      '//',
      'AppDelegate',
    );
    mod.modResults.contents = merge(
      withImport,
      INIT_TAG,
      [
        '#if canImport(GoogleMaps)',
        'GMSServices.provideAPIKey(Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as! String)',
        '#endif',
      ].join('\n'),
      MATCH_INIT,
      '//',
      'AppDelegate',
    );
    return mod;
  });

module.exports = (config, props) => {
  const explicitKey = props?.iosGoogleMapsApiKey;
  const enabled = Boolean(explicitKey || props?.iosGoogleMaps);
  config = withInfoPlist(config, mod => {
    if (!enabled) return mod;
    const apiKey = explicitKey || process.env.GOOGLE_MAPS_IOS_API_KEY;
    if (!apiKey) {
      throw new Error(
        `${PACKAGE_NAME}: GOOGLE_MAPS_IOS_API_KEY is not set (required when iosGoogleMaps is enabled).`,
      );
    }
    mod.modResults.GMSApiKey = apiKey;
    return mod;
  });
  config = withGoogleMapsPod(config, enabled);
  return withGoogleMapsAppDelegate(config, enabled);
};
