import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else "QRPermanent")
locales = ["fr", "en", "es", "pt-BR", "ar", "ln"]

def read_strings(path):
    result = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.startswith('"'):
            continue
        key, value = re.fullmatch(r'("(?:\\.|[^"\\])*") = ("(?:\\.|[^"\\])*");', line).groups()
        key, value = json.loads(key), json.loads(value)
        assert key not in result and value.strip(), (path, key)
        result[key] = value
    return result

source = read_strings(root / "fr.lproj/Localizable.strings")
required = {"Nouveau Code", "Mes Codes", "Studio PDF", "Réglages", "Langue", "Suivre l’iPhone", "Taille maximale"}
for locale in locales:
    folder = root / (locale + ".lproj")
    catalog = read_strings(folder / "Localizable.strings")
    assert catalog.keys() == source.keys(), locale
    assert required <= catalog.keys()
    assert "NSCameraUsageDescription" in read_strings(folder / "InfoPlist.strings")
    for key, value in catalog.items():
        placeholder = r'%(?:\d+\$)?(?:lld|@)'
        assert sorted(re.findall(placeholder, key)) == sorted(re.findall(placeholder, value)), (locale, key)
    print(f"{locale}: {len(catalog)} entries; {sum(catalog[k] == k for k in catalog)} identical to French (includes invariant terms)")
print("LOCALIZATION_RESOURCES_OK")

# Lingála may retain certain accepted loanwords, product terms, or unit labels.
# Every other key must have explicit non-French copy.
ln_catalog = read_strings(root / "ln.lproj/Localizable.strings")
same_by_design = {
    "Langue", "Mot de passe", "Lien / Réseau", "Lien", "Wi-Fi", "Réseau Wi-Fi",
    "500 Ko", "1 Mo", "2 Mo", "Ko", "Web", "Historique",
}
assert {key for key, value in ln_catalog.items() if key == value} == same_by_design
print("LINGALA_NO_UNINTENTIONAL_FRENCH_FALLBACK")
