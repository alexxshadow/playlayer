# Drawing and editing in Playlayer

## Pull a 3D object out of the wall

Draw a rectangle with either hand and keep the pinch closed. Look inside the rectangle and pinch with your other hand. The outline locks and the cyan box appears immediately. Pull the second hand toward you while holding the first pinch. Release both to dictate, say “Create me a teapot” and tap **Create**. A single pinch creates a flat layer.

Playlayer measures the second pinch movement along the wall normal, with a 6 cm starting depth and a 1.2 m cap. Depth also stops 20 cm short of the headset's position when the pull starts. The rectangle and depth bound the object. Models keep their proportions.

Create a picture or interactive drawing, then pull out a new volume. Say **“Now make this in 3D.”** The composer indicates the previous image, page or model. Tap that chip to remove it for a fresh design. The latest successfully completed creation wins, including refinements. A failed or cancelled request never replaces it. Queued jobs use the last success when their turn starts. Edits use the chosen model itself.

Every new 3D description and refinement goes to the Mac relay at `/solid`. The model designs the parts and RealityKit builds them on the headset. The relay fixes numeric mistakes and normalises colours. When geometry is unusable or cut off it can automatically request a second assembly with named shapes and mirrored details, keeping the same request and reference. A failed build keeps the original description for retry.

Playlayer opens straight into the room. Allow World Sensing and look slowly around the room, pausing at each wall. Cyan grids stay on drawable walls. Turn toward one to brighten it. The toolbar counts ready surfaces when the room is empty or you tap **+**. Pinch and drag diagonally at least 36 × 25 cm. Smaller strokes cancel.

Release to open the prompt at the size of the last visible rectangle. A cancelled pinch or lost wall clears the outline. If the size hint says to draw larger, start a new rectangle and keep dragging until the hint shows only dimensions.

The welding tip sprays sparks as you draw. When a new or revised creation appears, two bursts of confetti arc out from the bottom corners into the room. Drawing stays on the surface where the pinch began. Start a new rectangle after turning a corner. The app uses the detected mesh for both targeting and placement. It accepts vertical walls and broad, upright, unclassified surfaces at least 60 × 60 cm with room for a rectangle. Surfaces identified as doors, windows or furniture are excluded. An early unclassified patch can disappear as the scan improves.

- Release to start on-device dictation. Describe the creation and tap **Create** in the centre. Playlayer ends recording and sends the final transcript. If recognition finishes early, tap **Create** to send the text. Use the keyboard icon to type instead. Restored drafts wait for you to tap the microphone.
- **Carry** a model with one pinch on its body or white grip. Turn or walk while you hold it. Raise or lower your hand to reach a shelf or the floor, and pull toward you or push away to change depth.
- **Turn or resize a resting model** by holding both pinches. Turn the line between your hands like a dial to swivel the object upright. Spread or close your hands to change size. The base stays fixed through release. Let go with both hands before picking it up again with one hand.
- Release to drop the model. Gravity brings it to the highest scanned surface beneath its base centre. A model carried past the edge of a desk falls to the floor. If there is no scan beneath it, look down to find a surface. Grab it during the fall to catch it. Flat layers still move by their white grip between walls.
- Draw again on a clear area of any wall. The plus button temporarily dims existing layers so you can draw through their controls. Complete one rectangle or cancel to restore interaction.
- Photos fill the whole rectangle. The centre stays fixed and excess edges are cropped to preserve proportions. The original image is kept at full size.
- Tap the wand at the top left to change a creation. Describe the change and tap **Refine**. The original stays visible underneath. Close to keep it or choose **Start over** for a fresh prompt. The cross on a finished layer removes it. Confirm the bin to clear the room. After leaving, choose **Open room** to return.
- Each layer has an independent world anchor. Wall layers reappear after ARKit recognises the anchor and matching wall. Objects picked up directly follow their saved world anchor, including in open space. Moving keeps the same WebKit view alive. Relaunching resets running scripts. Older stock layers are hidden. Custom web and image layers still load.
