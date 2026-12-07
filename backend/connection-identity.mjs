// Provider metadata for duplicate review, never balances or access tokens.
const text = (value, max = 200) => typeof value === 'string'
  ? value.replace(/[\x00-\x1f\x7f]/g, '').trim().slice(0, max) : '';
const folded = value => text(value).toLocaleLowerCase('en-US').replace(/\s+/g, ' ');
export function accountIdentity(accounts, institution, fallback = '') {
  return {
    institutionId: text(institution?.institution_id, 256),
    institution: text(institution?.institution_name || institution?.name || fallback, 100),
    accounts: (Array.isArray(accounts) ? accounts : []).slice(0, 250).map(a => ({
      id: text(a?.account_id || a?.id, 256),
      persistentId: text(a?.persistent_account_id, 256),
      name: text(a?.name, 100), mask: text(a?.mask, 32),
      type: text(a?.type, 40), subtype: text(a?.subtype, 80),
    })),
  };
}
export function matchingAccounts(first, second, {authoritativeOnly = false} = {}) {
  if (!first || !second || !Array.isArray(first.accounts) || !Array.isArray(second.accounts)) return [];
  const sameInstitution = first.institutionId && second.institutionId
    ? first.institutionId === second.institutionId
    : folded(first.institution) && folded(first.institution) !== 'connected bank'
      && folded(first.institution) === folded(second.institution);
  if (!sameInstitution) return [];
  return first.accounts.flatMap(a => second.accounts.filter(b =>
    (a.persistentId && b.persistentId && a.persistentId === b.persistentId) ||
    (a.id && b.id && a.id === b.id &&
      !(a.persistentId && b.persistentId && a.persistentId !== b.persistentId)) ||
    // Last-four digits alone, names alone, and balances are never identities.
    (!authoritativeOnly && a.mask && b.mask && a.mask === b.mask && folded(a.name) &&
      folded(a.name) === folded(b.name) && a.type && a.type === b.type && a.subtype === b.subtype)
  ).map(b => ({first: a.id, second: b.id, name: a.name, mask: a.mask})));
}
export function duplicateIds(connections, id) {
  const current = connections[id]?.identity;
  return Object.entries(connections)
    .filter(([otherId, other]) => otherId !== id && matchingAccounts(current, other.identity).length)
    .map(([otherId]) => otherId);
}
