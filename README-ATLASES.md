# Atlases skeneris (iOS)

Īsta iPhone aplikācija atlases lapu skenēšanai: ar kameru noskenē lapas,
OCR nolasa pozīcijas (Bin, artikuls, daudzums) un sakārto visu pēc Bin.
Rāda nākamo binu un pogu "Paņemts".

## Kompilēšana

GitHub Actions workflow "Build iOS IPA" uz macos-latest runnera kompilē
bez paraksta un iepako `AtlasesSkeneris-unsigned.ipa`
(artifact + release `atlases-skeneris-ipa`).

## Instalēšana

1. Lejupielādē `AtlasesSkeneris-unsigned.ipa` telefonā.
2. Atver to ar SideStore vai LiveContainer — tie parakstīs ar tavu Apple ID.
3. Atļauj kameru, kad aplikācija prasa.

Bezmaksas Apple ID paraksts jāatjauno ik pēc 7 dienām
(SideStore to dara automātiski).
