module.exports = {
  rootDir: '/app',
  roots: ['/app', '/tests'],
  testTimeout: 60000,
  transform: {
    '^.+\\.tsx?$': ['ts-jest', {
      tsconfig: '/app/tests/tsconfig.json',
      isolatedModules: true,
    }],
  },
  moduleNameMapper: {
    '@mikro-orm/(.*)/package.json': '/app/packages/$1/package.json',
    '@mikro-orm/(.*)': '/app/packages/$1/src',
  },
  setupFiles: ['/app/tests/setup.ts'],
};
