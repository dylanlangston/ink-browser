const fs = require('fs');
const luamin = require('luamin');

const source = fs.readFileSync(process.argv[2], 'utf8');
process.stdout.write(luamin.minify(source));
