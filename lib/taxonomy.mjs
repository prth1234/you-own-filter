const rules = [
  ['TS', /\b(todo|to.do|remind|deadline|follow.up)\b/i],
  ['WK', /\b(project|meeting|agenda|client|roadmap|sprint)\b/i],
  ['LE', /\b(course|tutorial|research|study|lecture|reading list)\b/i],
  ['ID', /\b(idea|inspiration|brainstorm|prototype)\b/i],
  ['SH', /\b(shopping|wishlist|buy|product|discount|amazon|flipkart)\b/i],
  ['TR', /\b(travel|flight|hotel|itinerary|trip|reservation|maps\.google)\b/i],
  ['FD', /\b(recipe|ingredients|restaurant|cooking|meal|dinner)\b/i],
  ['PE', /\b(contact|phone number|email address|call at)\b/i],
  ['FN', /\b(invoice|budget|receipt|tax|payment|expense)\b/i],
  ['HL', /\b(workout|fitness|exercise|appointment|health)\b/i],
  ['DC', /\b(document|certificate|contract|manual|policy)\b/i],
  ['ME', /\b(movie|podcast|music|playlist|youtube|instagram|reel)\b/i],
];

/** @param {string} text */
export function suggestByKeyword(text) {
  return rules.find(([, pattern]) => pattern.test(text))?.[0] || 'GN';
}
