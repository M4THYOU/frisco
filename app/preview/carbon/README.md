# Carbon landing pages

Frisco supplies a small offline preset for newly generated product pages. The agent chooses it by adding the class `frisco-carbon` to a page wrapper. Existing designs and explicit user direction take priority. The preset uses the White palette from [@carbon/themes 11.88.0](https://www.npmjs.com/package/@carbon/themes/v/11.88.0) converted to scoped CSS variables (Apache-2.0) and the Latin 300, 400 and 600 normal faces from [@fontsource/ibm-plex-sans 5.3.1](https://www.npmjs.com/package/@fontsource/ibm-plex-sans/v/5.3.1) (OFL). Both licenses are included. The grid, plate and action layout are Frisco CSS.

The helper adds these resources at render and export time. Keep model source small and preserve the wrapper when editing. A custom page can override the preset with ordinary CSS.
