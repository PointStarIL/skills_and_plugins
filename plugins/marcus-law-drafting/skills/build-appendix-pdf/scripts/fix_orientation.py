#!/usr/bin/env python3
"""Auto-detect and fix page orientation using Tesseract OSD.

Iron Rule: Every image-based page must pass orientation check before binding.
Detects 0°/90°/180°/270° rotation and corrects automatically.

Requires: tesseract-ocr, pytesseract, Pillow
"""

import os
import tempfile
import subprocess
from typing import Tuple, Optional
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    raise ImportError("Pillow is required: pip install Pillow")


def check_tesseract_available() -> bool:
    """Check if Tesseract OCR is installed and accessible."""
    try:
        result = subprocess.run(['tesseract', '--version'],
                                capture_output=True, text=True, timeout=5)
        return result.returncode == 0
    except (FileNotFoundError, subprocess.TimeoutExpired):
        return False


def detect_orientation_osd(image_path: str) -> Tuple[int, float]:
    """
    Detect page orientation using Tesseract OSD (Orientation and Script Detection).

    Uses Tesseract's --psm 0 mode which returns orientation info without
    performing full OCR — fast and reliable for document pages.

    Args:
        image_path: Path to image file (JPEG, PNG, TIFF)

    Returns:
        Tuple of (rotation_degrees, confidence):
        - rotation_degrees: 0, 90, 180, or 270 - clockwise rotation that
          makes the page upright (Tesseract's "Rotate" value)
        - confidence: OSD confidence score

    Raises:
        RuntimeError: If Tesseract fails or returns no orientation data
    """
    try:
        result = subprocess.run(
            ['tesseract', image_path, 'stdout', '--psm', '0'],
            capture_output=True, text=True, timeout=30
        )

        # Parse "Rotate: NNN" - the clockwise rotation that makes the page upright.
        # Do NOT use "Orientation in degrees": it describes the current skew in the
        # opposite direction, and using it rotated 90/270 pages the wrong way.
        rotation = 0
        confidence = 0.0

        for line in result.stderr.split('\n') + result.stdout.split('\n'):
            line = line.strip()
            if line.startswith('Rotate:'):
                try:
                    rotation = int(line.split(':')[-1].strip()) % 360
                except ValueError:
                    pass
            elif 'Orientation confidence:' in line:
                try:
                    confidence = float(line.split(':')[-1].strip())
                except ValueError:
                    pass

        return rotation, confidence

    except subprocess.TimeoutExpired:
        print(f"Warning: Tesseract OSD timed out for {image_path}")
        return 0, 0.0
    except FileNotFoundError:
        print("Warning: Tesseract not found. Install with: apt install tesseract-ocr")
        return 0, 0.0


def fix_image_orientation(image_path: str, output_path: Optional[str] = None,
                          min_confidence: float = 2.0) -> Tuple[str, int]:
    """
    Detect and fix orientation of a single image.

    Args:
        image_path: Path to input image
        output_path: Path for corrected image (None = overwrite in place)
        min_confidence: Minimum OSD confidence to apply rotation (default 2.0)

    Returns:
        Tuple of (output_path, rotation_applied):
        - output_path: Where the corrected image was saved
        - rotation_applied: Degrees of rotation applied (0 if none needed)
    """
    if output_path is None:
        output_path = image_path

    rotation, confidence = detect_orientation_osd(image_path)

    if rotation == 0 or confidence < min_confidence:
        # No rotation needed or confidence too low
        if image_path != output_path:
            import shutil
            shutil.copy(image_path, output_path)
        return output_path, 0

    # rotation is clockwise; PIL's rotate() is counter-clockwise
    correction = rotation
    img = Image.open(image_path)
    img_corrected = img.rotate(-correction, expand=True)
    img_corrected.save(output_path)

    print(f"  Fixed orientation: rotated {correction}° clockwise (confidence {confidence:.1f})")
    return output_path, correction


def fix_pdf_page_orientations(pdf_path: str, output_path: Optional[str] = None,
                               min_confidence: float = 2.0,
                               output_dir: Optional[str] = None,
                               min_text_chars: int = 30) -> Tuple[str, dict]:
    """
    Check and fix the orientation of image-based pages in a PDF, losslessly.

    For each page:
      - A page with a text layer (min_text_chars or more extractable characters)
        is skipped: it was produced by a word processor, its orientation is
        already right, and OSD on rendered text is less reliable than on scans.
      - An image page is rendered at 150 dpi and run through Tesseract OSD.
        If OSD asks for a rotation with enough confidence, the page's /Rotate
        is updated. The page content is NOT rasterised or re-encoded, so size
        and quality are unchanged.

    Args:
        pdf_path: Input PDF.
        output_path: Where to write the corrected PDF. If None and output_dir is
            given, writes <output_dir>/<stem>_oriented.pdf; if both are None,
            overwrites pdf_path.
        min_confidence: Minimum OSD confidence to apply a rotation (default 2.0).
        output_dir: Directory for the output (used only when output_path is None).
        min_text_chars: Pages with at least this many text characters are skipped.

    Returns:
        (output_path, report) - report keys: 'pages_checked', 'pages_skipped_text',
        'pages_rotated', 'rotations' [{'page', 'rotation', 'confidence'}],
        'rotated_pages' [page numbers, 1-based].
    """
    import fitz  # PyMuPDF

    if output_path is None:
        if output_dir:
            output_path = os.path.join(output_dir, Path(pdf_path).stem + '_oriented.pdf')
        else:
            output_path = pdf_path

    report = {'pages_checked': 0, 'pages_skipped_text': 0, 'pages_rotated': 0,
              'rotations': [], 'rotated_pages': []}

    doc = fitz.open(pdf_path)
    temp_dir = tempfile.mkdtemp()
    try:
        for i, page in enumerate(doc):
            report['pages_checked'] += 1
            if len(page.get_text('text').strip()) >= min_text_chars:
                report['pages_skipped_text'] += 1
                continue
            img_path = os.path.join(temp_dir, f'page_{i + 1}.png')
            page.get_pixmap(dpi=150).save(img_path)  # rendered with current /Rotate
            rotation, confidence = detect_orientation_osd(img_path)
            if rotation and confidence >= min_confidence:
                page.set_rotation((page.rotation + rotation) % 360)
                report['pages_rotated'] += 1
                report['rotated_pages'].append(i + 1)
                report['rotations'].append({'page': i + 1, 'rotation': rotation,
                                            'confidence': confidence})
                print(f"  Page {i + 1}: rotated {rotation}° clockwise "
                      f"(confidence {confidence:.1f})")

        if report['pages_rotated']:
            if os.path.abspath(output_path) == os.path.abspath(pdf_path):
                tmp = output_path + '.tmp'
                doc.save(tmp, garbage=3, deflate=True)
                doc.close()
                os.replace(tmp, output_path)
            else:
                doc.save(output_path, garbage=3, deflate=True)
                doc.close()
        else:
            doc.close()
            if os.path.abspath(output_path) != os.path.abspath(pdf_path):
                import shutil
                shutil.copy(pdf_path, output_path)
        return output_path, report
    finally:
        import shutil
        shutil.rmtree(temp_dir, ignore_errors=True)


if __name__ == '__main__':
    print("fix_orientation.py — Auto-detect and fix page orientation")
    print(f"Tesseract available: {check_tesseract_available()}")

    # Self-test with a simple image
    test_img = '/tmp/test_orientation.jpg'
    if os.path.exists(test_img):
        rotation, confidence = detect_orientation_osd(test_img)
        print(f"Detected: {rotation}° (confidence: {confidence})")
