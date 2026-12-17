# frozen_string_literal: true

require_relative 'spec_helper'

# Register#initialize needs the full Lich runtime (parse_args, get_settings, item
# handling), so the class is extracted with load_lic_class and its page-selection
# seams are driven on bare instances.
#
# "read my register" prints one of two layouts, depending on the crafting display
# toggle (both documented in inventory-manager.lic#parse_deed_row):
#   toggle on:  "|   7 | Metal | an agonite ingot | 3V 98Q - pure --Sekmeht |"
#   toggle off: "   7 -- [Metal]  a deed for an agonite ingot (3V 98Q - pure --Sekmeht)"
# The table layout also has a header row whose page column reads "Page".
#
# The game signs every note with its writer's name ("--Sekmeht"). A note longer
# than the table's Notes column is cut off there, signature included.
#
# Covered: which pages `label all` (unlabeled only), `label force` (every page)
# and `label others` (no note, or a note not visibly signed by this character)
# turn to and label, in both layouts, and that header and totals lines never
# become a page. #label_page against real page reads: it writes the label,
# keeps this character's own note under keep_mine, and writes nothing on a blank
# page or a read that timed out. Also that labeling without writing_instrument stops before any
# game command, while a search needs none.
load_lic_class('register.lic', 'Register')

describe Register do
  let(:register) { Register.allocate }

  let(:table_layout) do
    [
      '| Page | Type  | Deed                  | Notes                     |',
      '|    3 | Metal | a bronze ingot        |                           |',
      '|    7 | Metal | an agonite ingot      | 3V 98Q - pure --Sekmeht   |',
      '|   12 | Wood  | some mistwood lumber  |                           |',
      '|  104 | Stone | a deed for a boulder  | 5V 40Q                    |',
      'Currently Stored: 4',
      'Maximum:  250'
    ]
  end

  let(:listing_layout) do
    [
      '   3 -- [Metal]  a deed for a bronze ingot',
      '   7 -- [Metal]  a deed for an agonite ingot (3V 98Q - pure --Sekmeht)',
      '  12 -- [Wood]  a deed for some mistwood lumber',
      ' 104 -- [Stone]  a deed for a boulder (5V 40Q)',
      'Currently stored: 4',
      'Maximum:  250'
    ]
  end

  # Feeds the register listing to #search and records each page #find_unlabeled
  # turns to and labels.
  def run_find_unlabeled(lines, *args)
    turned = []
    allow(DRC).to receive(:bput).with('read my register', any_args).and_return('Stored Deeds:')
    allow(register).to receive(:get).and_return(*lines)
    allow(register).to receive(:turn_register?) { |page| turned << page }
    allow(register).to receive(:label_page)
    register.find_unlabeled(*args)
    turned
  end

  describe '#find_unlabeled with force' do
    it 'labels every page of the table layout, notes or not' do
      expect(run_find_unlabeled(table_layout, :force)).to eq([3, 7, 12, 104])
      expect(register).to have_received(:label_page).exactly(4).times
    end

    it 'labels every page of the listing layout, notes or not' do
      expect(run_find_unlabeled(listing_layout, :force)).to eq([3, 7, 12, 104])
      expect(register).to have_received(:label_page).exactly(4).times
    end

    it 'never treats the table header row as a page' do
      expect(run_find_unlabeled(table_layout.first(1) + table_layout.last(1), :force)).to be_empty
    end

    it 'never treats the totals lines as pages' do
      expect(run_find_unlabeled(['Currently Stored: 4', 'Currently stored: 4', 'Maximum:  250'], :force)).to be_empty
    end
  end

  describe '#find_unlabeled without force (label all)' do
    it 'labels only the unlabeled pages of the table layout' do
      expect(run_find_unlabeled(table_layout, :all)).to eq([3, 12])
    end

    it 'labels only the unlabeled pages of the listing layout' do
      expect(run_find_unlabeled(listing_layout, :all)).to eq([3, 12])
    end

    it 'defaults to unlabeled-only when called without an argument' do
      expect(run_find_unlabeled(listing_layout)).to eq([3, 12])
    end
  end

  describe '#find_unlabeled with others' do
    before { $charname = 'Sekmeht' }
    after { $charname = nil }

    let(:mixed_table) do
      [
        '| Page | Type  | Deed                  | Notes                                               |',
        '|    1 | Skin  | some shadowleaf leath |                                                     |',
        '|    2 | Metal | an agonite ingot      | 3V 98Q - pure --Sekmeht                             |',
        '|    3 | Metal | a bronze ingot        | 5V 80Q --Kurtus                                     |',
        '|    4 | Weap  | a haralun greatsword  | 18V 91Q - 67.00% Haralun, 17.00% Acenite, 16.00% Co |',
        'Currently Stored: 4',
        'Maximum:  250'
      ]
    end

    let(:mixed_listing) do
      [
        '   1 -- [Skin]  a deed for some shadowleaf leather',
        '   2 -- [Metal]  a deed for an agonite ingot (3V 98Q - pure --Sekmeht)',
        '   3 -- [Metal]  a deed for a bronze ingot (5V 80Q --Kurtus)',
        'Currently stored: 3',
        'Maximum:  250'
      ]
    end

    it 'turns to unlabeled pages and pages someone else signed, skipping our own, in the table layout' do
      expect(run_find_unlabeled(mixed_table, :others)).to eq([1, 3, 4])
    end

    it 'turns to unlabeled pages and pages someone else signed, skipping our own, in the listing layout' do
      expect(run_find_unlabeled(mixed_listing, :others)).to eq([1, 3])
    end

    it 'has each page check the full note, since a long note hides its signature in the table' do
      run_find_unlabeled(mixed_table, :others)
      expect(register).to have_received(:label_page).with(keep_mine: true).exactly(3).times
    end

    it 'treats a note signed by someone whose name starts with ours as theirs' do
      table = ['|    5 | Metal | a tin ingot | 2V 50Q --Sekmehtian |', 'Maximum:  250']
      expect(run_find_unlabeled(table, :others)).to eq([5])
    end

    # The Notes column is 51 characters wide with one pad space before the "|".
    it 'rereads a full-width row whose visible signature may be cut off mid-name' do
      table = ['|    6 | Weap  | a haralun greatsword  | 18V 91Q - 67.00% Haralun, 17.00% Acenite, --Sekmeht |', 'Maximum:  250']
      expect(table.first[/\| ([^|]*) \|$/, 1].length).to eq(51)
      expect(run_find_unlabeled(table, :others)).to eq([6])
    end

    it 'trusts a signature with room to spare in the Notes column' do
      table = ['|    7 | Metal | an agonite ingot      | 3V 98Q - pure --Sekmeht                            |', 'Maximum:  250']
      expect(run_find_unlabeled(table, :others)).to be_empty
    end

    it 'leaves keep_mine off for label all and label force' do
      run_find_unlabeled(mixed_table, :force)
      expect(register).to have_received(:label_page).with(keep_mine: false).exactly(4).times
    end
  end

  # Page reads as Lich::Util.capture_command returns them: raw XML lines from the
  # "reads:" line up to (not including) the prompt. page_read is a live page read
  # from a DR log, line for line, with the property lines trimmed.
  describe '#label_page' do
    before do
      $charname = 'Mahtra'
      allow(DRC).to receive(:message)
      allow(register).to receive(:fput)
    end

    after { $charname = nil }

    def page_read(note = nil)
      lines = [
        'A <a exist="11265759" noun="deed">deed for some thick onyx-hide gloves with fitted seams</a> reads:',
        '"The bearer of this deed may tap it while inside of a crafting hall to have it traded for the material indicated."',
        '',
        "A detailed report of the item's properties are listed on the deed:",
        '<output class="mono"/>',
        '',
        '   --=== Crafted Item Properties ===--',
        '',
        '      Quality:       99 (masterfully-crafted)',
        '',
        '   --=== Leather Properties ===--',
        '',
        '      Quality:       99 (perfect quality (8/8))',
        '        Yards:       5',
        '   Workability:      40 (challenging to work with (5/10))',
        '',
        '<output class=""/>',
        '',
        'You think the item is ready for reclaiming in any Society Hall by now.',
        ''
      ]
      lines << note if note
      lines
    end

    let(:room_players) { "<component id='room players'>Also here: Kurtus.</component>" }

    def label(lines, status: :complete, **opts)
      allow(Lich::Util).to receive(:capture_command).and_return(Lich::Util::CommandCapture.new(lines: lines, status: status))
      register.label_page(**opts)
    end

    it 'writes the label for a page with no note' do
      expect(label(page_read)).to be(true)
      expect(register).to have_received(:fput).with('write 5V 99Q')
    end

    it 'reads the page up to the prompt, so the note after the reclaim line is seen' do
      label(page_read)
      expect(Lich::Util).to have_received(:capture_command).with('read my register', Register::PAGE_READ_START, hash_including(include_end: false))
    end

    it 'overwrites a note someone else signed under keep_mine' do
      expect(label(page_read('5V 99Q --Kurtus'), keep_mine: true)).to be(true)
      expect(register).to have_received(:fput).with('write 5V 99Q')
    end

    it 'keeps our own note under keep_mine' do
      expect(label(page_read('7V 89Q - 67.00% Lumium, 33.00% Tin --Mahtra'), keep_mine: true)).to be(false)
      expect(register).not_to have_received(:fput)
      expect(DRC).to have_received(:message).with('Keeping your note: 7V 89Q - 67.00% Lumium, 33.00% Tin --Mahtra')
    end

    it 'keeps our own note when a room update with text lands after it in the reply' do
      expect(label(page_read('5V 99Q --Mahtra') + [room_players, 'Kurtus just arrived.'], keep_mine: true)).to be(false)
      expect(register).not_to have_received(:fput)
    end

    it 'keeps our own note when a room update lands between the reclaim line and the note' do
      expect(label(page_read + [room_players, '5V 99Q --Mahtra'], keep_mine: true)).to be(false)
      expect(register).not_to have_received(:fput)
    end

    it 'treats a page with only a room update after the reclaim line as having no note' do
      expect(label(page_read + [room_players], keep_mine: true)).to be(true)
      expect(register).to have_received(:fput).with('write 5V 99Q')
    end

    it 'overwrites our own note without keep_mine (label force, label <page>)' do
      expect(label(page_read('5V 99Q --Mahtra'))).to be(true)
      expect(register).to have_received(:fput).with('write 5V 99Q')
    end

    it 'writes nothing on a blank page' do
      expect(label(['Page 4 is blank.'])).to be(false)
      expect(register).not_to have_received(:fput)
    end

    it 'writes nothing when the read timed out before the reclaim line' do
      expect(label(page_read.first(5), status: :no_end)).to be(false)
      expect(label([], status: :no_start)).to be(false)
      expect(register).not_to have_received(:fput)
      expect(DRC).to have_received(:message).with("Couldn't read this page, leaving it as it is.").twice
    end

    it 'writes nothing when the read timed out after the reclaim line, where the note may be missing' do
      expect(label(page_read, status: :no_end, keep_mine: true)).to be(false)
      expect(register).not_to have_received(:fput)
      expect(DRC).to have_received(:message).with("Couldn't read this page, leaving it as it is.")
    end
  end

  describe '#initialize' do
    before do
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:bput)
      allow(DRCI).to receive(:stow_hand)
      allow(register).to receive(:get_item)
      allow(register).to receive(:stow_item)
      allow(register).to receive(:turn_register?).and_return(true)
    end

    after do
      $left_hand = nil
      $right_hand = nil
    end

    def start(args, pen)
      $parsed_args = OpenStruct.new(args)
      $test_settings = OpenStruct.new(crafting_container: 'satchel', writing_instrument: pen)
      register.send(:initialize)
    end

    # Puts items in the character's hands, as DRC and DRCI's hand checks see them.
    def hold(left: nil, right: nil)
      $left_hand = left
      $right_hand = right
      allow(DRCI).to receive(:in_left_hand?) { |item| left.to_s.include?(item) }
      allow(DRCI).to receive(:in_right_hand?) { |item| right.to_s.include?(item) }
      allow(DRCI).to receive(:in_hands?) { |item| left.to_s.include?(item) || right.to_s.include?(item) }
    end

    describe 'hands' do
      before { allow(register).to receive(:find_unlabeled) }

      it 'stows both hands, gets the register and pen, and puts both away when holding neither' do
        hold(left: 'brass razor', right: 'oily potion')

        start({ label: 'label', others: 'others' }, 'stylus')

        expect(DRCI).to have_received(:stow_hand).with('left')
        expect(DRCI).to have_received(:stow_hand).with('right')
        expect(register).to have_received(:get_item).with('deed register')
        expect(register).to have_received(:get_item).with('stylus')
        expect(register).to have_received(:stow_item).with('stylus')
        expect(register).to have_received(:stow_item).with('deed register')
      end

      it 'keeps a held register in hand: no stow, no get, still held at the end' do
        hold(right: 'deed register')

        start({ label: 'label', others: 'others' }, 'stylus')

        expect(DRCI).not_to have_received(:stow_hand)
        expect(register).not_to have_received(:get_item).with('deed register')
        expect(register).not_to have_received(:stow_item).with('deed register')
        expect(register).to have_received(:get_item).with('stylus')
        expect(register).to have_received(:stow_item).with('stylus')
      end

      it 'stows only the other hand when it holds something else' do
        hold(left: 'brass razor', right: 'deed register')

        start({ label: 'label', others: 'others' }, 'stylus')

        expect(DRCI).to have_received(:stow_hand).with('left')
        expect(DRCI).not_to have_received(:stow_hand).with('right')
      end

      it 'keeps a held register and pen, getting and stowing neither' do
        hold(left: 'filigree stylus', right: 'deed register')

        start({ label: 'label', others: 'others' }, 'stylus')

        expect(DRCI).not_to have_received(:stow_hand)
        expect(register).not_to have_received(:get_item)
        expect(register).not_to have_received(:stow_item)
      end

      it 'stows a held pen for a search, which needs no pen' do
        hold(left: 'filigree stylus', right: 'deed register')
        allow(register).to receive(:search).and_return([])
        allow(register).to receive(:display_results)

        start({ query: 'bronze' }, 'stylus')

        expect(DRCI).to have_received(:stow_hand).with('left')
        expect(DRCI).not_to have_received(:stow_hand).with('right')
        expect(register).not_to have_received(:get_item)
      end
    end

    [nil, '', '  '].each do |pen|
      it "stops before any game command when labeling with writing_instrument #{pen.inspect}" do
        expect { start({ label: 'label', all: 'all' }, pen) }.to raise_error(SystemExit)

        expect(DRC).to have_received(:message).with('Labeling needs writing_instrument set in your YAML: the pen or quill to write deed labels with.')
        expect(DRCI).not_to have_received(:stow_hand)
        expect(register).not_to have_received(:get_item)
        expect(DRC).not_to have_received(:bput)
      end
    end

    it 'gets the writing instrument and labels when one is set' do
      allow(register).to receive(:find_unlabeled)

      start({ label: 'label', all: 'all' }, 'quill')

      expect(register).to have_received(:get_item).with('quill')
      expect(register).to have_received(:find_unlabeled)
    end

    { { all: 'all' } => :all, { force: 'force' } => :force, { others: 'others' } => :others }.each do |arg, mode|
      it "labels in #{mode} mode for label #{arg.values.first}" do
        allow(register).to receive(:find_unlabeled)

        start({ label: 'label' }.merge(arg), 'quill')

        expect(register).to have_received(:find_unlabeled).with(mode)
        expect(DRC).to have_received(:message).with(Register::LABEL_MODE_MESSAGES[mode])
      end
    end

    it 'searches without a writing instrument' do
      allow(register).to receive(:search).and_return([])
      allow(register).to receive(:display_results)

      start({ query: 'bronze' }, nil)

      expect(register).to have_received(:search).with('bronze')
      expect(register).not_to have_received(:get_item).with('')
    end
  end

  describe '#search' do
    it 'stops reading at the Maximum line' do
      allow(DRC).to receive(:bput).with('read my register', any_args).and_return('Stored Deeds:')
      allow(register).to receive(:get).and_return('   3 -- [Metal]  a deed for a bronze ingot', 'Maximum:  250', '   9 -- [Metal]  a deed for a tin ingot')

      expect(register.search('^\|?\s+\d+')).to eq(['   3 -- [Metal]  a deed for a bronze ingot'])
    end
  end
end
