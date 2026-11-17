const { getDefaultConfig } = require('expo/metro-config');

const config = getDefaultConfig(__dirname);

// Intercept Metro's module resolution
config.resolver.resolveRequest = (context, moduleName, platform) => {
  // If a package tries to import the Node 'ws' library, stub it out with an empty module.
  // React Native will naturally fall back to its own built-in global.WebSocket.
  if (moduleName === 'ws') {
    return {
      type: 'empty',
    };
  }
  
  // Otherwise, resolve normally
  return context.resolveRequest(context, moduleName, platform);
};

module.exports = config;