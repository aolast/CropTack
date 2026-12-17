// Resolve the locale before the page renders. A shared link can override it once.
const preference = 'croptack.language';
const choices = { en: 'index.html', zh: 'zh.html' };
const requested = new URLSearchParams(location.search).get('lang');
let saved;
try { saved = localStorage.getItem(preference); } catch {}
const supported = code => Object.hasOwn(choices, code);
const browserLanguage = () => (navigator.languages?.length ? navigator.languages : [navigator.language])
  .map(tag => tag.split('-')[0].toLowerCase()).find(supported) || 'en';
const current = document.documentElement.lang.split('-')[0];
const explicit = supported(requested) ? requested : undefined;
const preferred = explicit || (supported(saved) ? saved : browserLanguage());
if (preferred !== current) {
  location.replace(choices[preferred] + location.search + location.hash);
}

document.addEventListener('DOMContentLoaded', () => {
  const picker = document.querySelector('select');
  picker.value = explicit || (supported(saved) ? saved : '');
  picker.onchange = () => {
    const next = picker.value || browserLanguage();
    let url = choices[next];
    try {
      if (picker.value) localStorage.setItem(preference, picker.value);
      else localStorage.removeItem(preference);
    } catch {
      url = choices[next] + '?lang=' + next;
    }
    location.assign(url + location.hash);
  };
});
