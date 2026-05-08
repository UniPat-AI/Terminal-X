module.exports = {
  testTimeout: 60000,
  preset: 'ts-jest',
  testEnvironment: 'node',
  rootDir: '/app',
  roots: ['/app', '/tests'],
  testMatch: ['/tests/*.test.ts'],
  moduleDirectories: ['node_modules', '/app/node_modules'],
  moduleNameMapper: {
    '@mikro-orm/(.*)': '<rootDir>/packages/$1/src'
  },
  globals: {
    'ts-jest': {
      tsconfig: {
        module: 'commonjs',
        target: 'es2017',
        moduleResolution: 'node',
        strict: true,
        suppressImplicitAnyIndexErrors: true,
        esModuleInterop: true,
        experimentalDecorators: true,
        emitDecoratorMetadata: true,
        baseUrl: '/app',
        paths: {
          '@mikro-orm/*': ['packages/*/src']
        },
        skipLibCheck: true,
      },
      diagnostics: false,
    }
  }
};
