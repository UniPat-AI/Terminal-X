module.exports = {
  testTimeout: 30000,
  preset: "ts-jest",
  rootDir: "/app",
  roots: ["/tests"],
  globals: {
    "ts-jest": {
      diagnostics: false
    }
  },
  moduleNameMapper: {
    "@mikro-orm/mongo-highlighter": "<rootDir>/node_modules/@mikro-orm/mongo-highlighter",
    "@mikro-orm/sql-highlighter": "<rootDir>/node_modules/@mikro-orm/sql-highlighter",
    "@mikro-orm/(.*)": "<rootDir>/packages/$1/src"
  }
};
