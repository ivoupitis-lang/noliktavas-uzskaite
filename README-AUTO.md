# Auto skeneris (iOS)

Īsta SwiftUI aplikācija: dzīvā kamera, GPS ar adresi un ātrumu, auto atpazīšana
lokāli ar Vision (objektu klasifikācija, OCR numurzīmei un uzrakstiem,
marka/modelis no uzrakstiem uz auto), skenējumu vēsture ar foto un vietu,
automātiskā skenēšana ik pēc 8 sekundēm.

Marka tiek noteikta no nolasītajiem uzrakstiem (piem. OCTAVIA, ŠKODA) — ja
uzraksta nav redzams, aplikācija godīgi parāda, ka marku nenolasīja.

Kompilācija: GitHub Actions zarā `auto-skeneris`, neparakstīts IPA release
`auto-skeneris-ipa`. Instalē caur SideStore vai LiveContainer.
