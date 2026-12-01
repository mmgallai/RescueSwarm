import io
import unittest

from network import scale_result, shrink_image

try:
    from PIL import Image
except ImportError:  # the coordinator itself needs only the standard library
    Image = None


def jpeg(width, height, orientation=None):
    out = io.BytesIO()
    exif = Image.Exif()
    if orientation:
        exif[0x0112] = orientation
    Image.new("RGB", (width, height), (90, 120, 80)).save(out, "JPEG", exif=exif)
    return out.getvalue()


@unittest.skipIf(Image is None, "Pillow not installed")
class ShrinkImageTest(unittest.TestCase):
    def test_large_image_is_downscaled_to_max_side(self):
        data, scale = shrink_image(jpeg(4000, 3000), 2560)
        self.assertEqual(Image.open(io.BytesIO(data)).size, (2560, 1920))
        self.assertEqual(scale, {"original_width": 4000, "original_height": 3000,
                                 "sent_width": 2560, "sent_height": 1920})

    def test_small_image_is_sent_unchanged(self):
        original = jpeg(1200, 900)
        data, scale = shrink_image(original, 2560)
        self.assertIs(data, original)
        self.assertIsNone(scale)

    def test_exif_rotation_is_applied_before_resizing(self):
        # Orientation 6 = rotate 90 degrees: a stored 4000x3000 image is upright 3000x4000.
        data, scale = shrink_image(jpeg(4000, 3000, orientation=6), 2000)
        self.assertEqual(Image.open(io.BytesIO(data)).size, (1500, 2000))
        self.assertEqual((scale["original_width"], scale["original_height"]), (3000, 4000))


class ScaleResultTest(unittest.TestCase):
    def test_boxes_and_image_size_map_back_to_original_pixels(self):
        scale = {"original_width": 4000, "original_height": 3000, "sent_width": 2560, "sent_height": 1920}
        message = {"image_size": {"width": 2560, "height": 1920},
                   "detections": [{"label": "person", "confidence": .8, "box_xyxy": [1280, 960, 1312, 1000]},
                                  {"label": "person", "confidence": .5, "box_xyxy": [2500, 1900, 2560, 1920]}]}
        result = scale_result(message, scale)
        self.assertEqual(result["image_size"], {"width": 4000, "height": 3000})
        self.assertEqual(result["sent_image_size"], {"width": 2560, "height": 1920})
        self.assertEqual(result["detections"][0]["box_xyxy"], [2000, 1500, 2050, 1562.5])
        self.assertEqual(result["detections"][1]["box_xyxy"], [3906.25, 2968.75, 4000, 3000])


if __name__ == "__main__":
    unittest.main()
