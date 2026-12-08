"""
Generate synthetic claim documents for Sidecar Snowday 2, Lab 1.
All names, NPIs, members and amounts are fictional. No PHI.

    python3 generate_docs.py        -> writes PDFs into ./pdfs/
Requires: pip install reportlab
"""
import os
from reportlab.lib import colors
from reportlab.lib.pagesizes import letter
from reportlab.lib.styles import getSampleStyleSheet, ParagraphStyle
from reportlab.lib.units import inch
from reportlab.platypus import (SimpleDocTemplate, Paragraph, Spacer, Table,
                                TableStyle, PageBreak)

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "pdfs")
os.makedirs(OUT, exist_ok=True)

ss = getSampleStyleSheet()
H1 = ParagraphStyle("h1", parent=ss["Title"], fontSize=18, spaceAfter=4)
H2 = ParagraphStyle("h2", parent=ss["Heading2"], fontSize=12, spaceBefore=10, spaceAfter=4)
P = ParagraphStyle("p", parent=ss["Normal"], fontSize=9.5, leading=13)
SMALL = ParagraphStyle("s", parent=P, fontSize=8, textColor=colors.grey)


def grid(rows, widths, header=True):
    t = Table(rows, colWidths=widths)
    style = [("GRID", (0, 0), (-1, -1), 0.5, colors.grey),
             ("FONTSIZE", (0, 0), (-1, -1), 9),
             ("VALIGN", (0, 0), (-1, -1), "TOP")]
    if header:
        style += [("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#E8EEF4")),
                  ("FONTNAME", (0, 0), (-1, 0), "Helvetica-Bold")]
    t.setStyle(TableStyle(style))
    return t


def kv(pairs):
    t = Table([[Paragraph(f"<b>{k}</b>", P), Paragraph(v, P)] for k, v in pairs],
              colWidths=[1.7 * inch, 4.8 * inch])
    t.setStyle(TableStyle([("FONTSIZE", (0, 0), (-1, -1), 9),
                           ("BOTTOMPADDING", (0, 0), (-1, -1), 2)]))
    return t


def build(name, story):
    SimpleDocTemplate(os.path.join(OUT, name), pagesize=letter,
                      leftMargin=0.8 * inch, rightMargin=0.8 * inch,
                      topMargin=0.7 * inch, bottomMargin=0.7 * inch).build(story)
    print("wrote", name)


FOOT = Paragraph("SYNTHETIC DOCUMENT FOR TRAINING USE ONLY - NOT A REAL CLAIM", SMALL)

# --------------------------------------------------------------------------
# 1. Complete provider invoice (imaging + office visit)
# --------------------------------------------------------------------------
build("INV-1001_sunrise_orthopedics.pdf", [
    Paragraph("Sunrise Orthopedics", H1),
    Paragraph("4120 W Kennedy Blvd, Suite 300, Tampa, FL 33609 &middot; (813) 555-0142", P),
    Paragraph("NPI 1427388190 &middot; Tax ID 59-7712045", P),
    Spacer(1, 10),
    Paragraph("ITEMIZED STATEMENT / INVOICE", H2),
    kv([("Invoice #", "INV-1001"), ("Invoice date", "October 2, 2026"),
        ("Patient", "Zoe Nguyen"), ("Member ID", "M010005"),
        ("Insurance", "Sidecar Health - Employer Silver"),
        ("Rendering provider", "Dr. Alan Pierce, MD"),
        ("Referring provider", "Dr. Maria Lopez, MD (NPI 1093847562)")]),
    Spacer(1, 8),
    grid([["Date of service", "CPT", "Description", "Dx (ICD-10)", "Units", "Charge"],
          ["09/28/2026", "99214", "Office visit, established, moderate", "M25.561", "1", "$210.00"],
          ["09/28/2026", "73721", "MRI lower extremity joint w/o contrast", "M25.561, S83.511A", "1", "$1,850.00"],
          ["", "", "", "", "Total charges", "$2,060.00"],
          ["", "", "", "", "Payments", "$0.00"],
          ["", "", "", "", "Balance due", "$2,060.00"]],
         [0.95 * inch, 0.55 * inch, 2.3 * inch, 1.2 * inch, 0.85 * inch, 0.8 * inch]),
    Spacer(1, 8),
    Paragraph("Diagnosis: M25.561 Pain in right knee; S83.511A Sprain of anterior cruciate ligament of right knee, initial encounter.", P),
    Spacer(1, 20), FOOT])

# --------------------------------------------------------------------------
# 2. Incomplete provider invoice (no NPI, no diagnosis, no DOS)
# --------------------------------------------------------------------------
build("INV-1002_desert_imaging.pdf", [
    Paragraph("DESERT IMAGING CENTER", H1),
    Paragraph("2200 N Central Ave, Phoenix, AZ 85004", P),
    Spacer(1, 10),
    Paragraph("INVOICE", H2),
    kv([("Invoice #", "DIC-77831"), ("Billed to", "Sidecar Health"),
        ("Patient", "Owen Patel"), ("Member ID", "M010042")]),
    Spacer(1, 8),
    grid([["Procedure", "Code", "Amount"],
          ["CT abdomen and pelvis with contrast", "74177", "$2,400.00"],
          ["", "Amount due", "$2,400.00"]],
         [3.8 * inch, 1.2 * inch, 1.2 * inch]),
    Spacer(1, 8),
    Paragraph("Referring physician: not listed. Please remit within 30 days.", P),
    Spacer(1, 20), FOOT])

# --------------------------------------------------------------------------
# 3. Surgical invoice, multiple lines incl. anesthesia
# --------------------------------------------------------------------------
build("INV-1003_hill_country_surgical.pdf", [
    Paragraph("Hill Country Surgical Center", H1),
    Paragraph("1301 W 38th St, Austin, TX 78705 &middot; NPI 1780045123", P),
    Spacer(1, 10),
    Paragraph("FACILITY STATEMENT", H2),
    kv([("Account #", "HCS-20931"), ("Statement date", "October 5, 2026"),
        ("Patient", "Ruby Brooks"), ("Member ID", "M010118"),
        ("Plan", "Sidecar Health - Employer Gold"),
        ("Admit / discharge", "09/29/2026 / 09/29/2026 (outpatient surgery)")]),
    Spacer(1, 8),
    grid([["DOS", "Rev code", "CPT", "Description", "Charge"],
          ["09/29/2026", "0360", "29881", "Arthroscopy knee, meniscectomy medial OR lateral", "$9,750.00"],
          ["09/29/2026", "0370", "01400", "Anesthesia, open or arthroscopic knee procedure", "$1,280.00"],
          ["09/29/2026", "0250", "", "Pharmacy, general", "$145.00"],
          ["09/29/2026", "0272", "", "Sterile supplies", "$310.00"],
          ["", "", "", "Total", "$11,485.00"]],
         [0.95 * inch, 0.7 * inch, 0.6 * inch, 3.1 * inch, 1.0 * inch]),
    Spacer(1, 8),
    Paragraph("Principal diagnosis: S83.241A Other tear of medial meniscus, current injury, right knee, initial encounter.", P),
    Paragraph("Surgeon: Dr. Kevin Hayes, MD (NPI 1669001234).", P),
    Spacer(1, 20), FOOT])

# --------------------------------------------------------------------------
# 4. Invoice flagged as possible duplicate
# --------------------------------------------------------------------------
build("INV-1004_peachtree_dermatology.pdf", [
    Paragraph("Peachtree Dermatology", H1),
    Paragraph("3200 Peachtree Rd NE, Atlanta, GA 30305 &middot; NPI 1306958274", P),
    Spacer(1, 10),
    Paragraph("PATIENT INVOICE", H2),
    kv([("Invoice #", "PD-5512"), ("Date", "October 7, 2026"),
        ("Patient", "Eli Kim"), ("Member ID", "M010077")]),
    Spacer(1, 8),
    grid([["DOS", "CPT", "Description", "Dx", "Charge"],
          ["10/03/2026", "17110", "Destruction benign lesions, up to 14", "L82.1", "$310.00"]],
         [0.95 * inch, 0.6 * inch, 3.0 * inch, 0.8 * inch, 1.0 * inch]),
    Spacer(1, 10),
    Paragraph("<b>Billing note:</b> This invoice may duplicate claim PD-5498 submitted 10/04/2026 for the same date of service. "
              "Please disregard if already processed.", P),
    Spacer(1, 20), FOOT])

# --------------------------------------------------------------------------
# 5. EOB from another payer (coordination of benefits), with a denied line
# --------------------------------------------------------------------------
build("EOB-2001_coordination_of_benefits.pdf", [
    Paragraph("Explanation of Benefits", H1),
    Paragraph("Gulf States Mutual Insurance &middot; THIS IS NOT A BILL", P),
    Spacer(1, 8),
    kv([("Member", "Liam Chen"), ("Sidecar Member ID", "M010021 (secondary coverage)"),
        ("Gulf States ID", "GSM-448812"), ("Claim number", "GSM-C-90311"),
        ("Provider", "Valley Cardiology Associates, Columbus OH (NPI 1669473820)"),
        ("Processed", "October 6, 2026")]),
    Spacer(1, 8),
    grid([["DOS", "Service", "Billed", "Allowed", "Plan paid", "Member owes", "Code"],
          ["10/02/2026", "93306 Echocardiogram complete", "$1,120.00", "$780.00", "$624.00", "$156.00", ""],
          ["10/02/2026", "99204 New patient visit", "$325.00", "$0.00", "$0.00", "$0.00", "N130"],
          ["", "Totals", "$1,445.00", "$780.00", "$624.00", "$156.00", ""]],
         [0.85 * inch, 2.0 * inch, 0.75 * inch, 0.7 * inch, 0.75 * inch, 0.85 * inch, 0.5 * inch]),
    Spacer(1, 8),
    Paragraph("<b>Remark codes:</b> N130 - Consult plan benefit documents for information about restrictions for this service. "
              "Office visit on the same day as a diagnostic procedure is not separately payable.", P),
    Paragraph("Deductible applied: $0.00 &middot; Coinsurance applied: $156.00 (20%).", P),
    Paragraph("To appeal, write to Gulf States Mutual within 180 days of this notice.", P),
    Spacer(1, 20), FOOT])

# --------------------------------------------------------------------------
# 6. Sidecar-style EOB for out-of-network ER
# --------------------------------------------------------------------------
build("EOB-2002_out_of_network_er.pdf", [
    Paragraph("Sidecar Health - Explanation of Benefits", H1),
    Paragraph("This is not a bill. Keep for your records.", P),
    Spacer(1, 8),
    kv([("Member", "Noah Rivera"), ("Member ID", "M010042"), ("Plan", "Employer Silver"),
        ("Claim ID", "CLM-0612233"), ("Facility", "Mercy General Hospital, Dallas TX (out of network)"),
        ("Date of service", "09/14/2026"), ("Processed", "October 9, 2026")]),
    Spacer(1, 8),
    grid([["Service", "CPT", "Charged", "Benefit Amt", "Sidecar paid", "Your balance"],
          ["Emergency visit, high severity", "99285", "$4,180.00", "$1,377.00", "$1,377.00", "$2,803.00"],
          ["CT head without contrast", "70450", "$2,120.00", "$610.00", "$610.00", "$1,510.00"],
          ["Totals", "", "$6,300.00", "$1,987.00", "$1,987.00", "$4,313.00"]],
         [1.9 * inch, 0.55 * inch, 1.0 * inch, 1.0 * inch, 0.9 * inch, 0.95 * inch]),
    Spacer(1, 8),
    Paragraph("Diagnosis: R51.9 Headache, unspecified.", P),
    Paragraph("<b>Note:</b> This facility is outside the network. If this was an emergency, federal No Surprises Act "
              "protections may apply and you may appeal within 180 days.", P),
    Spacer(1, 20), FOOT])

# --------------------------------------------------------------------------
# 7. Member-submitted cash receipt (missing NPI and codes)
# --------------------------------------------------------------------------
build("RCPT-3001_urgent_care_receipt.pdf", [
    Paragraph("QuickCare Urgent Care", H1),
    Paragraph("Store #18 &middot; 900 E 7th Ave, Tampa, FL", P),
    Spacer(1, 10),
    Paragraph("RECEIPT", H2),
    kv([("Date", "10/05/2026 4:42 PM"), ("Patient", "Ava Shah"), ("Paid by", "VISA ****4418")]),
    Spacer(1, 8),
    grid([["Item", "Amount"],
          ["Visit + rapid strep test", "$95.00"],
          ["Total paid", "$95.00"]],
         [4.0 * inch, 1.5 * inch]),
    Spacer(1, 10),
    Paragraph("Thank you for visiting QuickCare! Request an itemized statement at the front desk for insurance.", P),
    Paragraph("<i>Member note attached to upload: \"Please reimburse - member ID M010099.\"</i>", P),
    Spacer(1, 20), FOOT])

# --------------------------------------------------------------------------
# 8. Medical record / clinical note (2 pages)
# --------------------------------------------------------------------------
build("MR-4001_orthopedic_clinic_note.pdf", [
    Paragraph("Sunrise Orthopedics - Clinic Note", H1),
    kv([("Patient", "Zoe Nguyen"), ("Member ID", "M010005"), ("DOB", "04/11/1988"),
        ("Visit date", "10/12/2026"), ("Provider", "Dr. Alan Pierce, MD (NPI 1427388190)")]),
    Paragraph("Chief complaint", H2),
    Paragraph("Follow-up of right knee pain after a fall while running on 09/20/2026. Reviewing MRI results.", P),
    Paragraph("History of present illness", H2),
    Paragraph("36-year-old female presents 3 weeks after a twisting injury to the right knee. Reports instability when "
              "descending stairs, intermittent swelling, and pain rated 5/10. No locking. Has been using ice and "
              "ibuprofen 400 mg as needed. Works as a teacher and is on her feet most of the day.", P),
    Paragraph("Imaging", H2),
    Paragraph("MRI right knee (09/28/2026): Partial-thickness tear of the anterior cruciate ligament. Small joint effusion. "
              "Menisci intact. No fracture.", P),
    Paragraph("Examination", H2),
    Paragraph("Mild effusion. Lachman test 1+ with firm endpoint. Full range of motion with discomfort at end flexion. "
              "Neurovascularly intact.", P),
    PageBreak(),
    Paragraph("Assessment", H2),
    Paragraph("1. S83.511A Sprain of anterior cruciate ligament of right knee (partial tear).<br/>"
              "2. M25.561 Pain in right knee.", P),
    Paragraph("Plan", H2),
    Paragraph("- Physical therapy 2x per week for 8 weeks (CPT 97110, 97140), focus on quadriceps and hamstring strengthening.<br/>"
              "- Hinged knee brace for activity.<br/>"
              "- Continue NSAIDs as needed.<br/>"
              "- Surgery not recommended at this time; reconsider if instability persists after 3 months of therapy.<br/>"
              "- Return to clinic in 6 weeks.", P),
    Paragraph("Patient education", H2),
    Paragraph("Discussed expected recovery timeline of 3-4 months. Patient asked about cost of physical therapy; advised to "
              "check Benefit Amounts in the Sidecar Health app before booking.", P),
    Spacer(1, 20),
    Paragraph("Electronically signed: Alan Pierce, MD - 10/12/2026 3:15 PM", P),
    Spacer(1, 10), FOOT])
