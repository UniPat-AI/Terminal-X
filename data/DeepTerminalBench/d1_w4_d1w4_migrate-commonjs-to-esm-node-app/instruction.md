# Migrate TaskFlow API from CommonJS to ES Modules

You have a Node.js backend application called TaskFlow API sitting in `/app/`. Right now it uses the old-school CommonJS module system -- `require()`, `module.exports`, the whole deal. Your job is to migrate the entire codebase over to ES Modules (`import`/`export`), making sure everything works correctly with Node's ESM resolution rules.

This isn't just a find-and-replace job. CJS and ESM have real differences in how they handle things like directory globals, dynamic loading, JSON files, and circular dependencies, so you'll need to think through each file carefully.

Here's what the project looks like:

```
/app/
├── package.json
├── src/
│   ├── index.js                 (entry point, uses __dirname)
│   ├── config/
│   │   ├── loader.js            (reads JSON with require(), uses __dirname)
│   │   └── validator.js         (conditional require, dynamic require with variable path)
│   ├── routes/
│   │   ├── api.js               (re-exports via module.exports.X = require(...), mixed exports)
│   │   ├── health.js            (module.exports = function)
│   │   └── auth.js              (dynamic require for strategy, circular dep with routes/api)
│   ├── middleware/
│   │   ├── logger.js            (uses __filename, mixed module.exports + exports.X)
│   │   └── auth.js              (circular dependency with routes/api)
│   ├── utils/
│   │   ├── helpers.js           (mixed exports: module.exports = {} then exports.X = ...)
│   │   ├── crypto.js            (require.resolve usage)
│   │   └── format.js            (exports.X = function pattern throughout)
│   └── services/
│       ├── db.js                (dynamic require based on config, module.exports = Class)
│       └── cache.js             (module.exports = Class, uses __dirname)
├── data/
│   └── defaults.json
└── test/
    └── basic.test.js            (uses require() and __dirname)
```

## What you need to do

**First things first:** add `"type": "module"` to `package.json`. Without that, Node won't treat `.js` files as ES modules.

**Convert all the `require()` calls to `import` statements.** The straightforward ones like `const x = require('x')` just become `import x from 'x'`, and destructured requires like `const { a, b } = require('x')` become `import { a, b } from 'x'`. One thing that trips people up: in ESM, all local module imports MUST have explicit `.js` file extensions. So `import foo from './foo'` won't work -- it has to be `import foo from './foo.js'`.

**Convert all the exports.** `module.exports = X` becomes `export default X`. The `exports.X = function() {...}` pattern becomes `export function X() {...}`. Some files use both `module.exports = {...}` AND `exports.X = ...` together (which works in CJS because they share the same reference). You'll need to consolidate those into a single coherent ESM export strategy.

**Replace `__dirname` and `__filename`.** These CJS globals simply don't exist in ES modules. The standard workaround is:
```javascript
import { fileURLToPath } from 'url';
import { dirname } from 'path';
const __filename = fileURLToPath(import.meta.url);
const __dirname = dirname(__filename);
```
You'll find `__dirname` in `index.js`, `config/loader.js`, and `services/cache.js`, and `__filename` in `middleware/logger.js`.

**Handle dynamic requires.** Several files use `require()` with variable paths computed at runtime. You can't do that with a static `import` statement. Instead, use `await import(variablePath)`. Remember that `await import()` returns a module namespace object where the default export lives at `.default`, and any function that uses `await` must be marked `async`.

**Handle JSON imports.** CJS lets you `require('./file.json')` like it's nothing. ESM can't do that with static imports. The cleanest approach is to use `createRequire` from the built-in `module` package:
```javascript
import { createRequire } from 'module';
const require = createRequire(import.meta.url);
const jsonData = require('./file.json');
```

**Handle `require.resolve()`.** This function doesn't exist in ESM either. Same fix -- use `createRequire`:
```javascript
import { createRequire } from 'module';
const require = createRequire(import.meta.url);
const resolvedPath = require.resolve('moduleName');
```

**Convert re-exports.** The pattern `module.exports.X = require('./sub')` should become `export { default as X } from './sub.js'`.

**Convert conditional requires.** When you see `if (cond) { const x = require('x') }` inside a function, it needs to become `if (cond) { const { default: x } = await import('x') }`, and the enclosing function needs to be `async`.

**Replace the `require.main === module` check.** The ESM equivalent is:
```javascript
import { fileURLToPath } from 'url';
if (process.argv[1] === fileURLToPath(import.meta.url)) { ... }
```

**Preserve circular dependencies.** There are circular imports between `routes/api.js` and `middleware/auth.js`, and also `routes/auth.js` referencing `routes/api.js`. CJS handles these through cached partial objects; ESM uses live bindings with hoisting. Make sure these relationships still work after migration.

## Rules

You cannot add any new npm packages. Don't change the application logic or behavior. Every `.js` file needs to be valid ES module syntax when you're done. Don't rename any files to `.mjs`. Don't reorganize the directory structure. All local imports must use `.js` extensions.

## How you'll be checked

After migration, these things must all be true:
- `package.json` has `"type": "module"`
- No `require()` calls remain in source files (except the ones inside `createRequire` usage for JSON and resolve)
- No `module.exports` or `exports.X =` patterns remain anywhere
- All `__dirname`/`__filename` usages are replaced with the `import.meta.url` + `fileURLToPath` + `dirname` pattern
- All import paths for local modules end with `.js`
- Dynamic imports use `await import()` with proper `async` handling
- `require.resolve()` is replaced with a `createRequire`-based solution
