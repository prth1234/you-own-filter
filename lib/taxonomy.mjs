import rules from './keyword-rules.json' with { type: 'json' };

const keywordPatterns = rules.map(({ category, pattern }) => ({
  category,
  matcher: new RegExp(pattern, 'i'),
}));

/** @param {string} text */
export function suggestByKeyword(text) {
  return keywordPatterns.find(({ matcher }) => matcher.test(text))?.category ?? 'GN';
}
