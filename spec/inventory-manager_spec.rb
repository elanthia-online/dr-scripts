# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'tmpdir'
require_relative 'spec_helper'

load_lic_class('inventory-manager.lic', 'InventoryManager')
load_lic_class('inventory-manager.lic', 'InventoryManagerGui')
load_lic_class('inventory-manager.lic', 'InventoryManagerGtkGui')
load_lic_class('inventory-manager.lic', 'InventoryManagerWebGui')

RSpec.describe InventoryManager do
  describe '.search_matcher' do
    def matches(query, *lines)
      matcher = described_class.search_matcher(query)
      lines.select { |line| matcher.call(line) }
    end

    it 'does a case-insensitive substring match on a plain term' do
      expect(matches('Pouch', 'a red POUCH', 'a red sack')).to eq(['a red POUCH'])
    end

    it 'treats regex characters in a plain term literally' do
      expect(matches('gem|pouch', 'a gem pouch', 'a gem|pouch tag')).to eq(['a gem|pouch tag'])
      expect(matches('a.b', 'axb', 'a.b')).to eq(['a.b'])
    end

    it 'treats a term wrapped in slashes as a regex' do
      expect(matches('/gem|pouch/', 'a gem', 'a pouch', 'a sack')).to eq(['a gem', 'a pouch'])
    end

    it 'matches a regex case-insensitively' do
      expect(matches('/^a RED/', 'a red pouch', 'not a red pouch')).to eq(['a red pouch'])
    end

    it 'ignores whitespace around the slashes' do
      expect(matches('  /sack$/  ', 'a sack', 'a sack of rocks')).to eq(['a sack'])
    end

    it 'treats a term with only one slash as plain text' do
      expect(matches('/gem', 'a /gem', 'a gem')).to eq(['a /gem'])
      expect(matches('gem/', 'gem/', 'gem')).to eq(['gem/'])
    end

    it 'treats an empty pair of slashes as plain text rather than a match-everything regex' do
      expect(matches('//', 'a gem', 'http://x')).to eq(['http://x'])
    end

    it 'falls back to the text between the slashes when the regex does not compile, and reports why' do
      errors = []
      matcher = described_class.search_matcher('/gem(/') { |error| errors << error }

      expect(errors.length).to eq(1)
      expect(errors.first).to be_a(RegexpError)
      expect(matcher.call('a gem( token')).to be(true)
      expect(matcher.call('a gem')).to be(false)
    end

    context 'with a runaway pattern' do
      # The backreference defeats Ruby's backtracking memoization, so this
      # pattern is exponential on a long run of a's that cannot match.
      let(:runaway) { '/^(a+)+\\1$/' }
      let(:slow_line) { "#{'a' * 30}!" }

      before { stub_const('InventoryManager::SEARCH_REGEX_TIMEOUT', 0.01) }

      it 'matches normally until it times out' do
        expect(described_class.search_matcher(runaway).call('aaaa')).to be(true)
      end

      it 'treats the timed-out line as a non-match and reports it once' do
        errors = []
        matcher = described_class.search_matcher(runaway) { |error| errors << error }

        expect(matcher.call(slow_line)).to be(false)
        expect(matcher.call(slow_line)).to be(false)
        expect(errors.map(&:class)).to eq([Regexp::TimeoutError])
      end

      it 'stops matching for the rest of the search, so one runaway costs one timeout' do
        matcher = described_class.search_matcher(runaway)
        matcher.call(slow_line)

        expect(matcher.call('aaaa')).to be(false)
      end
    end

    it 'does not yield for a valid regex or a plain term' do
      expect { |probe| described_class.search_matcher('/gem/', &probe) }.not_to yield_control
      expect { |probe| described_class.search_matcher('gem(', &probe) }.not_to yield_control
    end

    it 'tolerates nil text such as a row with no container' do
      expect(described_class.search_matcher('/gem/').call(nil)).to be(false)
      expect(described_class.search_matcher('gem').call(nil)).to be(false)
    end
  end

  describe '#search_for_item' do
    let(:manager) do
      described_class.allocate.tap do |m|
        m.instance_variable_set(:@version_string, :version)
        m.instance_variable_set(:@item_data, item_data)
      end
    end
    let(:item_data) do
      {
        version: ['2.00'],
        Alpha: ['a gem pouch (in container a backpack) (character)',
                'a red gem pouch (in container a backpack) (character)'],
        Beta: ['a sack of rocks (vault)']
      }
    end
    let(:messages) { [] }

    before do
      allow(DRC).to receive(:message) { |text| messages << text }
    end

    after { $script_vars = nil }

    # parse_args hands the script the term downcased; variable keeps it as typed.
    def search(typed, nested: false)
      $script_vars = ["search #{typed}", 'search', typed]
      manager.search_for_item(typed.downcase, nested)
    end

    it 'keeps uppercase escapes that parse_args would have downcased' do
      search('/\Aa \S+ gem/')

      expect(messages).to eq(['Checking Alpha:', 'Match 1): a red gem pouch (character)', "Found 1 match on Alpha\n"])
    end

    it 'shows a deep vault row without its container chain' do
      item_data[:Beta] = ['a gem (nested container - a box (nested container - a pouch (in container - a backpack))) (in vault) (vault)']

      search('gem')

      expect(messages).to include('Match 1): a gem (in vault) (vault)')
    end

    it 'searches nesting text only when nest is requested' do
      search('/in container/')
      expect(messages).to eq(['No matches for /in container/.'])

      search('/in container/', nested: true)
      expect(messages).to include("Found 2 matches on Alpha\n")
    end

    it 'reports only characters with a match and never the version row' do
      search('/sack|2\.00/')

      expect(messages).to eq(['Checking Beta:', 'Match 1): a sack of rocks (vault)', "Found 1 match on Beta\n"])
    end

    it 'warns and searches the text between the slashes when the regex is invalid' do
      search('/pouch(/')

      expect(messages.first).to match(%r{\Ainventory-manager: /pouch\(/ is not a valid regex .*between the slashes instead\.\z})
      expect(messages.last).to eq('No matches for /pouch(/.')
    end

    it 'says so when nothing matches anywhere, instead of printing nothing' do
      search('/pouch$/')

      expect(messages).to eq(['No matches for /pouch$/.'])
    end

    it 'warns that results are incomplete when the pattern times out' do
      stub_const('InventoryManager::SEARCH_REGEX_TIMEOUT', 0.01)
      item_data[:Beta] = ["#{'a' * 30}! (vault)"]
      search('/^(a+)+\\1$/')

      expect(messages).to eq(['inventory-manager: /^(a+)+\\1$/ took too long to match and was stopped, so these results are incomplete.',
                              'No matches for /^(a+)+\\1$/.'])
    end

    it 'falls back to the parsed term when variable has no matching argument' do
      $script_vars = nil
      manager.search_for_item('red', false)

      expect(messages).to include('Match 1): a red gem pouch (character)')
    end
  end

  describe '#add_vault_family' do
    let(:manager) do
      described_class.allocate.tap do |m|
        m.instance_variable_set(:@active_character, :Alpha)
        m.instance_variable_set(:@item_data, { Alpha: ['a sack of rocks (Family)'] })
        m.instance_variable_set(:@inventory_ignores, [])
        m.instance_variable_set(:@vault_surfaces, [])
      end
    end
    let(:messages) { [] }
    let(:no_access) do
      'You currently do not have access to VAULT FAMILY.  You will need to use VAULT PAY CONVERT to convert an urchin runner for this purpose.'
    end
    let(:no_access_note) do
      'inventory-manager: you do not have access to VAULT FAMILY (the game says to use VAULT PAY CONVERT), so there is nothing to save.'
    end

    before do
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(manager).to receive(:save_item_data)
    end

    it 'waits for the no-access refusal too, so it is not retried as a timeout' do
      sent = nil
      allow(Lich::Util).to receive(:issue_command) do |_command, start_pattern, **|
        sent = start_pattern
        [no_access]
      end

      expect { manager.add_vault_family }.to raise_error(SystemExit)
      expect(Lich::Util).to have_received(:issue_command).once
      expect(no_access).to match(sent)
      expect('Vault Inventory:').to match(sent)
    end

    it 'exits with the no-access note and saves nothing' do
      allow(manager).to receive(:capture_command).and_return([no_access])

      expect { manager.add_vault_family }.to raise_error(SystemExit)
      expect(messages).to eq([no_access_note])
      expect(manager).not_to have_received(:save_item_data)
    end

    it 'spots the refusal when the line carries XML' do
      allow(manager).to receive(:capture_command).and_return(["<pushBold/>#{no_access}<popBold/>"])

      expect { manager.add_vault_family }.to raise_error(SystemExit)
      expect(messages).to eq([no_access_note])
    end

    it 'keeps the saved family vault rows for the next save in the same run' do
      allow(manager).to receive(:capture_command).and_return([no_access])

      expect { manager.add_vault_family }.to raise_error(SystemExit)
      expect(manager.instance_variable_get(:@item_data)[:Alpha]).to eq(['a sack of rocks (Family)'])
    end

    it 'restarts sorter before exiting' do
      $running_scripts << 'sorter'
      allow(manager).to receive(:stop_script) { $running_scripts.delete('sorter') }
      allow(manager).to receive(:capture_command).and_return([no_access])

      expect { manager.add_vault_family }.to raise_error(SystemExit)
      expect($started_scripts).to eq([['sorter']])
    end
  end

  describe '#add_vault_standard' do
    let(:manager) do
      described_class.allocate.tap do |m|
        m.instance_variable_set(:@active_character, :Alpha)
        m.instance_variable_set(:@item_data, { Alpha: ['a sack of rocks (vault)'] })
        m.instance_variable_set(:@inventory_ignores, [])
        m.instance_variable_set(:@vault_surfaces, [])
      end
    end
    let(:messages) { [] }
    let(:rent_due) { "You can't access your vault at this time.  Rent is due." }

    before do
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(manager).to receive(:save_item_data)
    end

    it 'waits for the rent refusal too, so it is not retried as a timeout' do
      sent = nil
      allow(Lich::Util).to receive(:issue_command) do |_command, start_pattern, **|
        sent = start_pattern
        [rent_due]
      end

      expect { manager.add_vault_standard }.to raise_error(SystemExit)
      expect(Lich::Util).to have_received(:issue_command).once
      expect(rent_due).to match(sent)
      expect('Vault Inventory:').to match(sent)
    end

    it 'exits with the rent note and saves nothing' do
      allow(manager).to receive(:capture_command).and_return([rent_due])

      expect { manager.add_vault_standard }.to raise_error(SystemExit)
      expect(messages).to eq(['Pay yer rent, ya slob!'])
      expect(manager).not_to have_received(:save_item_data)
    end

    it 'spots the refusal when the line carries XML' do
      allow(manager).to receive(:capture_command).and_return(["<pushBold/>#{rent_due}<popBold/>"])

      expect { manager.add_vault_standard }.to raise_error(SystemExit)
      expect(messages).to eq(['Pay yer rent, ya slob!'])
    end

    context 'when the vault is being moved between branch offices' do
      let(:in_transit) { 'Your possessions are being transferred from one branch office to another.' }
      let(:transit_note) { 'inventory-manager: your vault is being moved between branch offices. Try again later.' }

      it 'waits for the transfer refusal too, so it is not retried as a timeout' do
        sent = nil
        allow(Lich::Util).to receive(:issue_command) do |_command, start_pattern, **|
          sent = start_pattern
          [in_transit]
        end

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(Lich::Util).to have_received(:issue_command).once
        expect(in_transit).to match(sent)
      end

      it 'exits with a try-again-later note and saves nothing' do
        allow(manager).to receive(:capture_command).and_return([in_transit])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(messages).to eq([transit_note])
        expect(manager).not_to have_received(:save_item_data)
      end

      it 'spots the refusal when the line carries XML' do
        allow(manager).to receive(:capture_command).and_return(["<pushBold/>#{in_transit}<popBold/>"])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(messages).to eq([transit_note])
      end

      it 'restarts sorter before exiting' do
        $running_scripts << 'sorter'
        allow(manager).to receive(:stop_script) { $running_scripts.delete('sorter') }
        allow(manager).to receive(:capture_command).and_return([in_transit])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect($started_scripts).to eq([['sorter']])
      end
    end

    it 'keeps the saved vault rows when the game gives no usable response' do
      allow(manager).to receive(:capture_command).and_return([])

      manager.add_vault_standard
      expect(manager.instance_variable_get(:@item_data)[:Alpha]).to eq(['a sack of rocks (vault)'])
      expect(manager).not_to have_received(:save_item_data)
    end

    it 'keeps the saved vault rows when the rent is due' do
      allow(manager).to receive(:capture_command).and_return([rent_due])

      expect { manager.add_vault_standard }.to raise_error(SystemExit)
      expect(manager.instance_variable_get(:@item_data)[:Alpha]).to eq(['a sack of rocks (vault)'])
    end

    context 'when the character has no vault rented' do
      let(:not_rented) { 'You currently do not have a vault rented.' }
      let(:not_rented_note) { 'inventory-manager: you do not have a vault rented, so there is nothing to save.' }

      it 'waits for the no-vault refusal too, so it is not retried as a timeout' do
        sent = nil
        allow(Lich::Util).to receive(:issue_command) do |_command, start_pattern, **|
          sent = start_pattern
          [not_rented]
        end

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(Lich::Util).to have_received(:issue_command).once
        expect(not_rented).to match(sent)
      end

      it 'exits with the no-vault note and saves nothing' do
        allow(manager).to receive(:capture_command).and_return([not_rented])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(messages).to eq([not_rented_note])
        expect(manager).not_to have_received(:save_item_data)
      end

      it 'spots the refusal when the line carries XML' do
        allow(manager).to receive(:capture_command).and_return(["<pushBold/>#{not_rented}<popBold/>"])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(messages).to eq([not_rented_note])
      end

      it 'keeps the saved vault rows for the next save in the same run' do
        allow(manager).to receive(:capture_command).and_return([not_rented])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(manager.instance_variable_get(:@item_data)[:Alpha]).to eq(['a sack of rocks (vault)'])
      end
    end

    context 'when the character stands next to a vault carousel' do
      let(:near_carousel) do
        "It seems silly to summon an urchin while you're this close to a carousel.  " \
          'You can speak to the Rundmolen Dwarves to resolve this yourself.'
      end
      let(:carousel_note) { 'inventory-manager: VAULT STANDARD does not work this close to a vault carousel. Move away from the carousel and try again.' }

      it 'waits for the carousel refusal too, so it is not retried as a timeout' do
        sent = nil
        allow(Lich::Util).to receive(:issue_command) do |_command, start_pattern, **|
          sent = start_pattern
          [near_carousel]
        end

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(Lich::Util).to have_received(:issue_command).once
        expect(near_carousel).to match(sent)
      end

      it 'exits with the carousel note and saves nothing' do
        allow(manager).to receive(:capture_command).and_return([near_carousel])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(messages).to eq([carousel_note])
        expect(manager).not_to have_received(:save_item_data)
        expect(manager.instance_variable_get(:@item_data)[:Alpha]).to eq(['a sack of rocks (vault)'])
      end

      it 'spots the refusal when the line carries XML' do
        allow(manager).to receive(:capture_command).and_return(["<pushBold/>#{near_carousel}<popBold/>"])

        expect { manager.add_vault_standard }.to raise_error(SystemExit)
        expect(messages).to eq([carousel_note])
      end
    end

    it 'restarts sorter before exiting' do
      $running_scripts << 'sorter'
      allow(manager).to receive(:stop_script) { $running_scripts.delete('sorter') }
      allow(manager).to receive(:capture_command).and_return([rent_due])

      expect { manager.add_vault_standard }.to raise_error(SystemExit)
      expect($started_scripts).to eq([['sorter']])
    end

    it 'saves a normal listing' do
      allow(manager).to receive(:capture_command)
        .and_return(['Vault Inventory:', '  a steel box'].map(&:dup))

      manager.add_vault_standard

      expect(messages).to be_empty
      expect(manager).to have_received(:save_item_data).with('vault')
      # The header line is not indented, so it is never taken for an item.
      expect(manager.instance_variable_get(:@item_data)[:Alpha]).to eq(['a steel box (in vault) (vault)'])
    end

    it 'does not treat an item named like the refusal as one' do
      allow(manager).to receive(:capture_command)
        .and_return(['Vault Inventory:', "  a note reading \"#{rent_due}\""].map(&:dup))

      manager.add_vault_standard

      expect(manager).to have_received(:save_item_data).with('vault')
    end
  end

  describe '#add_register_inv' do
    let(:manager) do
      described_class.allocate.tap do |m|
        m.instance_variable_set(:@active_character, :Alpha)
        m.instance_variable_set(:@item_data, { Alpha: ['a steel deed (register)'] })
        m.instance_variable_set(:@inventory_ignores, [])
      end
    end
    let(:messages) { [] }
    let(:read_refusal) { "You shouldn't read somebody else's deed book." }
    let(:turn_refusal) { "You shouldn't do that to somebody else's deed book." }
    let(:note) { described_class::REGISTER_NOT_YOURS_NOTE }

    before do
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(DRC).to receive(:bput).and_return('You flip your deed register to the contents page.')
      allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
      allow(DRCI).to receive(:stow_item?).and_return(true)
      allow(manager).to receive(:save_item_data)
    end

    context "when the register belongs to someone else" do
      it 'waits for the read refusal too, so it is not retried as a timeout' do
        sent = nil
        allow(Lich::Util).to receive(:issue_command) do |_command, start_pattern, **|
          sent = start_pattern
          [read_refusal]
        end

        expect { manager.add_register_inv }.to raise_error(SystemExit)
        expect(Lich::Util).to have_received(:issue_command).once
        expect(read_refusal).to match(sent)
        expect('Stored Deeds:').to match(sent)
      end

      it 'exits with a note, saves nothing and still stows the register' do
        allow(manager).to receive(:capture_command).and_return([read_refusal])

        expect { manager.add_register_inv }.to raise_error(SystemExit)
        expect(messages).to eq([note])
        expect(manager).not_to have_received(:save_item_data)
        expect(DRCI).to have_received(:stow_item?).with('register')
      end

      it 'spots the read refusal when the line carries XML' do
        allow(manager).to receive(:capture_command).and_return(["<pushBold/>#{read_refusal}<popBold/>"])

        expect { manager.add_register_inv }.to raise_error(SystemExit)
        expect(messages).to eq([note])
      end

      it 'stops at the turn refusal without reading, and stows the register' do
        allow(DRC).to receive(:bput).and_return(turn_refusal)
        allow(manager).to receive(:capture_command)

        expect { manager.add_register_inv }.to raise_error(SystemExit)
        expect(DRC).to have_received(:bput).with('turn my register to contents', anything, anything, described_class::REGISTER_NOT_YOURS)
        expect(manager).not_to have_received(:capture_command)
        expect(messages).to eq([note])
        expect(DRCI).to have_received(:stow_item?).with('register')
      end

      it 'matches a curly apostrophe too' do
        curly = [0x2019].pack('U')
        expect("You shouldn#{curly}t read somebody else#{curly}s deed book.").to match(described_class::REGISTER_NOT_YOURS)
      end
    end

    it 'reads an empty register in one try when the reply carries the XML link tag' do
      empty = 'You haven\'t stored any deeds in this <a exist="8673337" noun="register">register</a>.  It can hold 100 deeds in total.'
      sent = nil
      allow(Lich::Util).to receive(:issue_command) do |_command, start_pattern, **|
        sent = start_pattern
        empty.match?(start_pattern) ? [empty] : []
      end

      manager.add_register_inv

      expect(Lich::Util).to have_received(:issue_command).once
      expect(empty).to match(sent)
      expect(messages).to be_empty
      expect(manager.instance_variable_get(:@item_data)[:Alpha]).to be_empty
      expect(manager).to have_received(:save_item_data).with('register')
    end

    it 'saves an empty register and stows it' do
      allow(manager).to receive(:capture_command)
        .and_return(["You haven't stored any deeds in this register."])

      manager.add_register_inv

      expect(messages).to be_empty
      expect(manager).to have_received(:save_item_data).with('register')
      expect(DRCI).to have_received(:stow_item?).with('register')
    end
  end

  describe 'saving where each vault item is' do
    let(:surfaces) { ['a brass hook', 'a steel wire rack', 'a small shelf', 'a top drawer', 'a middle drawer', 'a bottom drawer', 'a large shelf'] }
    let(:ignores) { ['[', 'Roundtime', 'Vault Inventory', 'The last note'] }
    let(:manager) do
      described_class.allocate.tap do |m|
        m.instance_variable_set(:@active_character, :Ecth)
        m.instance_variable_set(:@item_data, { Ecth: ['an old row (vault)', 'a family row (Family)', 'a worn pack (worn) (character)'] })
        m.instance_variable_set(:@inventory_ignores, ignores)
        m.instance_variable_set(:@vault_surfaces, surfaces)
      end
    end

    before do
      allow(DRC).to receive(:message)
      allow(manager).to receive(:save_item_data)
    end

    def saved_after(command_result, &scan)
      allow(manager).to receive(:capture_command).and_return(command_result.map(&:dup))
      scan.call
      manager.instance_variable_get(:@item_data)[:Ecth]
    end

    context 'with VAULT STANDARD output as the game sends it' do
      # Lines from Ecth's 2026-11-07 vault, XML links and number padding included.
      let(:listing) do
        [
          'Vault Inventory:',
          '     (1)  some <a exist="12575660" noun="stones">waermodi stones</a>',
          '     (243) a <a exist="12575501" noun="bag">pristine white canvas duffel bag slung with a wide leather strap</a>',
          '          (244) a <a exist="12575524" noun="belt">flame red weapons belt with a Warrior Mage Guild crest buckle</a>',
          '          (9)  a <a exist="12575523" noun="backsheath">grey sharkskin backsheath</a>',
          '     a <a exist="12575479" noun="shelf">large shelf</a>',
          '     a <a exist="12575476" noun="drawer">top drawer</a>',
          '     a <a exist="12575473" noun="hook">brass hook</a>',
          '     (288) a <a exist="12575470" noun="sack">sea-green sack embroidered with seashells and starfish</a>',
          '          (289) a <a exist="12575472" noun="towel">forest green towel embroidered with a golden dragon</a>',
          'The last note indicates that your vault contains 579 items -- but as hurried as it was written, you can\'t be certain the number is absolutely accurate.',
          'Roundtime: 5 sec.'
        ]
      end

      it 'tags loose items in vault and contained items with their container too' do
        expect(saved_after(listing) { manager.add_vault_standard }).to eq(
          [
            'a family row (Family)',
            'a worn pack (worn) (character)',
            'some waermodi stones (in vault) (vault)',
            'a pristine white canvas duffel bag slung with a wide leather strap (in vault) (vault)',
            'a flame red weapons belt with a Warrior Mage Guild crest buckle (in container - a pristine white canvas duffel bag slung with a wide leather strap) (in vault) (vault)',
            'a grey sharkskin backsheath (in container - a pristine white canvas duffel bag slung with a wide leather strap) (in vault) (vault)',
            'a sea-green sack embroidered with seashells and starfish (in vault) (vault)',
            'a forest green towel embroidered with a golden dragon (in container - a sea-green sack embroidered with seashells and starfish) (in vault) (vault)'
          ]
        )
      end

      it 'drops empty furniture even when it is not in inventory_manager_vault_surfaces' do
        manager.instance_variable_set(:@vault_surfaces, [])

        saved = saved_after(listing) { manager.add_vault_standard }

        expect(saved.grep(/shelf|drawer|hook/)).to be_empty
      end

      it 'skips the header and footer even with no ignores configured' do
        manager.instance_variable_set(:@inventory_ignores, [])

        saved = saved_after(listing) { manager.add_vault_standard }

        expect(saved.grep(/Vault Inventory|last note|Roundtime/)).to be_empty
        expect(saved.length).to eq(8)
      end

      it 'restarts sorter once saved' do
        $running_scripts << 'sorter'
        allow(manager).to receive(:stop_script) { $running_scripts.delete('sorter') }

        saved_after(listing) { manager.add_vault_standard }

        expect($started_scripts).to eq([['sorter']])
        expect(manager).to have_received(:save_item_data).with('vault').once
      end
    end

    context 'with items on vault furniture' do
      let(:listing) do
        [
          'Vault Inventory:',
          '     (1)  a steel nodachi',
          '     a large shelf',
          '          (2)  a windsteel mask',
          '          (3)  a burlap sack',
          '               (4)  a forest green towel',
          '     a top drawer',
          '          (5)  some sewing needles',
          '     a brass hook',
          '     (6)  a leather sling'
        ]
      end

      it 'says which piece of furniture holds each one, and how' do
        saved = saved_after(listing) { manager.add_vault_standard }

        expect(saved.grep(/\(vault\)\z/)).to eq(
          [
            'a steel nodachi (in vault) (vault)',
            'a windsteel mask (on a large shelf) (vault)',
            'a burlap sack (on a large shelf) (vault)',
            'a forest green towel (in container - a burlap sack) (on a large shelf) (vault)',
            'some sewing needles (in a top drawer) (vault)',
            'a leather sling (in vault) (vault)'
          ]
        )
      end
    end

    context 'with deep or unusual nesting' do
      let(:listing) do
        [
          'Vault Inventory:',
          '     (1)  a backpack',
          '          (2)  a pouch',
          '               (3)  a box',
          '                    (4)  a gem',
          '          (5)  Toothy\'s lucky charm',
          '          (6)  a rope',
          '     (7)  a sword'
        ]
      end

      it 'files every item under its real parent, however deep' do
        saved = saved_after(listing) { manager.add_vault_standard }

        expect(saved.grep(/\(vault\)\z/)).to eq(
          [
            'a backpack (in vault) (vault)',
            'a pouch (in container - a backpack) (in vault) (vault)',
            'a box (nested container - a pouch (in container - a backpack)) (in vault) (vault)',
            'a gem (nested container - a box (nested container - a pouch (in container - a backpack))) (in vault) (vault)',
            'Toothy\'s lucky charm (in container - a backpack) (in vault) (vault)',
            'a rope (in container - a backpack) (in vault) (vault)',
            'a sword (in vault) (vault)'
          ]
        )
      end

      it 'keeps a numbered item named like furniture as an item' do
        saved = saved_after(['Vault Inventory:', '     (1)  a brass hookah', '          (2)  a pipe bowl']) { manager.add_vault_standard }

        expect(saved.grep(/\(vault\)\z/)).to eq(
          ['a brass hookah (in vault) (vault)', 'a pipe bowl (in container - a brass hookah) (in vault) (vault)']
        )
      end

      it 'keeps an ignored container as the parent of what is inside it' do
        manager.instance_variable_set(:@inventory_ignores, ['a pouch'])

        saved = saved_after(listing) { manager.add_vault_standard }

        expect(saved).not_to include(a_string_starting_with('a pouch '))
        expect(saved).to include('a box (nested container - a pouch (in container - a backpack)) (in vault) (vault)')
      end
    end

    context 'with the vault book, which numbers nothing' do
      let(:listing) do
        [
          'Vault Inventory:',
          '    a sea-green sack embroidered with seashells and starfish',
          '      a forest green towel embroidered with a golden dragon',
          '    a brass hook',
          '    a large shelf',
          '      a windsteel mask',
          '    a deep emerald silk haversack adorned with an onyx crescent',
          '      a sleek ice-veined leather thigh quiver wrapped in silversteel mesh'
        ]
      end

      before do
        allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
        allow(DRCI).to receive(:stow_item?).and_return(true)
      end

      it 'finds the furniture by name and tags every item' do
        allow(manager).to receive(:fput)

        saved = saved_after(listing) { manager.add_vault_book }

        expect(saved.grep(/\(vault\)\z/)).to eq(
          [
            'a sea-green sack embroidered with seashells and starfish (in vault) (vault)',
            'a forest green towel embroidered with a golden dragon (in container - a sea-green sack embroidered with seashells and starfish) (in vault) (vault)',
            'a windsteel mask (on a large shelf) (vault)',
            'a deep emerald silk haversack adorned with an onyx crescent (in vault) (vault)',
            'a sleek ice-veined leather thigh quiver wrapped in silversteel mesh (in container - a deep emerald silk haversack adorned with an onyx crescent) (in vault) (vault)'
          ]
        )
      end
    end

    it 'tags the family vault the same way' do
      saved = saved_after(['Vault Inventory:', '     (1)  a coil of rope', '          (2)  a hook']) { manager.add_vault_family }

      expect(saved).to include('a coil of rope (in vault) (Family)', 'a hook (in container - a coil of rope) (in vault) (Family)')
      expect(saved).not_to include('a family row (Family)')
      expect(saved).to include('an old row (vault)')
    end

    it 'tags rummaged items as loose in the vault and skips the furniture' do
      line = 'You rummage through a secure vault and see a steel hhr\'ata, a brass hook, a large shelf and a translucent blown-glass inkpot.'

      saved = saved_after([line]) { manager.add_vault_regular_inv }

      expect(saved.grep(/\(vault\)\z/)).to eq(
        ["a steel hhr'ata (in vault) (vault)", 'a translucent blown-glass inkpot (in vault) (vault)']
      )
    end

    it 'gives storage box rows no vault spot' do
      saved = saved_after(['Storage Box Inventory:', '    a crate', '      a lid']) { manager.send(:check_inventory, 'read my storage book', /Storage/, 'caravan_box') }

      # The parent's own tag is not asserted: outside Lich, String#to_s does not
      # dup, so the old parser's container label picks it up here only.
      expect(saved.last(2)).to match([eq('a crate (caravan_box)'), start_with('a lid (in container - a crate')])
      expect(saved.grep(/in vault/)).to be_empty
    end

    it 'shows the spot but not the container chain in a plain search' do
      row = 'a forest green towel (in container - a sea-green sack) (on a large shelf) (vault)'

      expect(manager.strip_nesting(row)).to eq('a forest green towel (on a large shelf) (vault)')
      expect(manager.strip_nesting('a windsteel mask (on a large shelf) (vault)')).to eq('a windsteel mask (on a large shelf) (vault)')
    end

    it 'hides a container chain of any depth in a plain search' do
      deep = 'a gem (nested container - a box (nested container - a pouch (in container - a backpack))) (in vault) (vault)'

      expect(manager.strip_nesting(deep)).to eq('a gem (in vault) (vault)')
      expect(manager.strip_nesting('a box (nested container - a pouch (in container - a backpack)) (in vault) (vault)')).to eq('a box (in vault) (vault)')
    end

    it 'hides the chain whatever characters the names use' do
      expect(manager.strip_nesting('a 2nd gem (in container - a backpack) (eddy)')).to eq('a 2nd gem (eddy)')
      expect(manager.strip_nesting('a gem, cut (in container - a St. Elmo pack (closed)) (worn) (eddy)')).to eq('a gem, cut (worn) (eddy)')
      expect(manager.strip_nesting('a sack (closed) (in container - a backpack) (eddy)')).to eq('a sack (closed) (eddy)')
    end

    it 'leaves a row alone when the chain has no closing paren' do
      row = 'a gem (in container - a pouch (closed) (eddy)'

      expect(manager.strip_nesting(row)).to eq(row)
    end
  end
end

RSpec.describe InventoryManagerGui do
  describe '.parse_row' do
    it 'reads the spot of a loose vault item' do
      row = described_class.parse_row('Ecth', 'a sea-green sack (in vault) (vault)')

      expect(row.to_h.slice(:source, :name, :container, :location)).to eq(source: 'vault', name: 'a sea-green sack', container: nil, location: 'in vault')
    end

    it 'files an item sitting on furniture under that furniture' do
      row = described_class.parse_row('Ecth', 'a windsteel mask (on a large shelf) (vault)')

      expect(row.to_h.slice(:name, :container, :nested, :location)).to eq(name: 'a windsteel mask', container: 'a large shelf', nested: false, location: 'on a large shelf')
    end

    it 'keeps the real container of something in a bag on a shelf' do
      row = described_class.parse_row('Ecth', 'a towel (nested container - a pouch (in container - a sack)) (in a top drawer) (Family)')

      expect(row.to_h.slice(:source, :name, :container, :nested, :location)).to eq(source: 'Family', name: 'a towel', container: 'a pouch', nested: true, location: 'in a top drawer')
    end

    it 'reads rows saved before spots existed as it always did' do
      row = described_class.parse_row('Ecth', 'a towel (in container - a sea-green sack) (vault)')

      expect(row.to_h.slice(:name, :container, :location)).to eq(name: 'a towel', container: 'a sea-green sack', location: nil)
    end

    it 'looks for a spot only on vault rows' do
      row = described_class.parse_row('Ecth', 'a rock (in a pinch) (character)')

      expect(row.to_h.slice(:name, :location)).to eq(name: 'a rock (in a pinch)', location: nil)
    end
  end

  describe '#detail_for' do
    let(:gui) { described_class.allocate }

    it 'names the shelf once for an item sitting on it' do
      row = described_class.parse_row('Ecth', 'a windsteel mask (on a large shelf) (vault)')

      expect(gui.detail_for(row, false)).to eq('on a large shelf')
    end

    it 'names the container and then the spot' do
      row = described_class.parse_row('Ecth', 'a towel (in container - a sack) (in vault) (vault)')

      expect(gui.detail_for(row, false)).to eq('in a sack, in vault')
      expect(gui.detail_for(row, true)).to eq('in vault')
    end
  end
end

RSpec.describe InventoryManagerGtkGui do
  describe '#refill' do
    # Stands in for Gtk::TreeStore: append_row only needs append to hand back
    # something it can index, so each appended row is a plain hash.
    let(:store) do
      Class.new do
        attr_reader :rows

        def initialize
          @rows = []
        end

        def clear
          @rows.clear
        end

        def append(_parent)
          {}.tap { |iter| @rows << iter }
        end
      end.new
    end
    let(:status) { Struct.new(:text).new }
    let(:row) { described_class::Row }
    let(:rows) do
      [
        row.new('Alpha', 'character', 'a red gem pouch', 'a backpack', false, false, nil, ''),
        row.new('Alpha', 'character', 'a backpack', nil, false, true, nil, ''),
        row.new('Beta', 'vault', 'a Blue sack', nil, false, false, nil, '')
      ]
    end
    let(:gui) { described_class.allocate.tap { |g| g.instance_variable_set(:@rows, rows) } }

    def items_for(query)
      gui.refill(store, status, query: query, character: nil, nest: false)
      store.rows.select { |iter| iter[described_class::COL_KIND] == 'item' }.map { |iter| iter[described_class::COL_LABEL] }
    end

    it 'shows every item for an empty query' do
      expect(items_for('  ')).to contain_exactly('a red gem pouch', 'a backpack', 'a Blue sack')
    end

    it 'anchors a regex to the item name, not the stored row' do
      expect(items_for('/sack$/')).to eq(['a Blue sack'])
    end

    it 'finds items on furniture by the furniture, but not the whole vault by "vault"' do
      rows << described_class.parse_row('Beta', 'a windsteel mask (on a large shelf) (vault)')
      rows << described_class.parse_row('Beta', 'a loose rope (in vault) (vault)')

      expect(items_for('shelf')).to eq(['a windsteel mask'])
      expect(items_for('vault')).to be_empty
    end

    it 'also matches a regex against the container' do
      expect(items_for('/^a back/')).to contain_exactly('a red gem pouch', 'a backpack')
    end

    it 'keeps a half-typed pattern as a substring search without raising' do
      expect(items_for('/gem(')).to be_empty
      expect(status.text).to eq('0 matches for "/gem("')
    end

    it 'flags a runaway pattern in the status line' do
      stub_const('InventoryManager::SEARCH_REGEX_TIMEOUT', 0.01)
      rows << row.new('Beta', 'vault', "#{'a' * 30}!", nil, false, false, nil, '')

      items_for('/^(a+)+\\1$/')

      expect(status.text).to end_with('(pattern took too long, results incomplete)')
    end
  end
end

RSpec.describe 'inventory-manager GUI selection' do
  let(:webui_api) { Module.new { def self.webui_contract_version = '2.54.0' } }
  let(:presentation) { true }
  let(:webui) do
    enabled = presentation
    Module.new { define_singleton_method(:presentation_enabled?) { enabled } }
  end

  context 'on a Lich with the native WebUI' do
    before do
      stub_const('Lich::API', webui_api)
      stub_const('Lich::WebUI', webui)
    end

    it 'uses the native page' do
      expect(InventoryManagerGui.view_class).to eq(InventoryManagerWebGui)
    end

    it 'still uses the native page where HAVE_GTK is the compatibility shim' do
      stub_const('HAVE_GTK', true)

      expect(InventoryManagerGui.view_class).to eq(InventoryManagerWebGui)
    end

    context 'with windows turned off (--no-gui)' do
      let(:presentation) { false }

      it 'opens nothing, since HAVE_GTK is false there too' do
        stub_const('HAVE_GTK', false)

        expect(InventoryManagerGui.view_class).to be_nil
      end
    end

    context 'with a contract major version this page was not written for' do
      let(:webui_api) { Module.new { def self.webui_contract_version = '3.0.0' } }

      it 'falls back to the GTK window' do
        stub_const('HAVE_GTK', true)

        expect(InventoryManagerGui.view_class).to eq(InventoryManagerGtkGui)
      end
    end
  end

  context 'on Lich 5.26.0, whose Lich::API has no WebUI methods and which loads GTK' do
    before { stub_const('Lich::API', Module.new { def self.active_sessions = [] }) }

    it 'uses the GTK window' do
      stub_const('HAVE_GTK', true)

      expect(InventoryManagerGui.view_class).to eq(InventoryManagerGtkGui)
    end
  end

  context 'on a Lich that can open no window' do
    it 'finds no window' do
      hide_const('HAVE_GTK')

      expect(InventoryManagerGui.view_class).to be_nil
    end

    it 'says so and points at the text commands from gui' do
      hide_const('HAVE_GTK')
      allow(DRC).to receive(:message)

      InventoryManager.allocate.launch_gui

      expect(DRC).to have_received(:message).with(a_string_including('needs a Lich session that can open windows'))
      expect(DRC).to have_received(:message).with('The text commands still work: ;inventory-manager list <name>, ;inventory-manager search <item>')
    end
  end
end

RSpec.describe InventoryManagerGui do
  let(:row) { described_class::Row }

  describe '#build_tree' do
    let(:gui) do
      described_class.allocate.tap do |g|
        g.instance_variable_set(:@rows, [
                                  described_class.parse_row('Alpha', 'a leather backpack (worn) (character)'),
                                  described_class.parse_row('Alpha', 'a red pouch (in container - a leather backpack) (character)'),
                                  described_class.parse_row('Alpha', 'a gem (nested container - a red pouch (in container - a leather backpack)) (character)'),
                                  described_class.parse_row('Beta', 'a sack (in vault) (vault)')
                                ])
      end
    end

    it 'lists every parent before its children, with keys unique within the build' do
      rows = gui.build_tree(query: '', character: nil, nest: true).rows

      expect(rows.map(&:key).uniq.length).to eq(rows.length)
      rows.each_with_index do |tree_row, index|
        next unless tree_row.parent

        expect(rows.first(index).map(&:key)).to include(tree_row.parent)
      end
    end

    it 'nests containers under what holds them and counts each character' do
      rows = gui.build_tree(query: '', character: nil, nest: true).rows
      by_label = rows.to_h { |tree_row| [tree_row.label, tree_row] }

      expect(by_label['a gem'].parent).to eq(by_label['a red pouch'].key)
      expect(by_label['a red pouch'].parent).to eq(by_label['a leather backpack'].key)
      expect(by_label['Alpha'].detail).to eq('3 items')
      expect(by_label['a red pouch'].kind).to eq('container')
    end

    it 'describes what is shown in the status line' do
      expect(gui.build_tree(query: '', character: nil, nest: true).status).to eq('4 items across 2 characters')
      expect(gui.build_tree(query: 'gem', character: 'Alpha', nest: false).status).to eq('1 match for "gem"')
    end
  end

  describe '#export_rows' do
    let(:dir) { Dir.mktmpdir }
    let(:gui) do
      described_class.allocate.tap do |g|
        g.instance_variable_set(:@db_path, File.join(dir, 'inventory.yaml'))
        g.instance_variable_set(:@status_lines, [])
        g.define_singleton_method(:show_status) { |text| @status_lines << text }
        g.define_singleton_method(:show_status_link) { |text, uri, label| @status_lines << [text, uri, label] }
      end
    end

    after { FileUtils.remove_entry(dir) }

    it 'writes the RFC 4180 CSV the GUI has always written' do
      allow(DRC).to receive(:message)
      stub_const('DATA_DIR', dir)
      rows = [
        described_class.parse_row('Alpha', 'a "lucky" coin, worn smooth (in container - a red pouch) (character)'),
        described_class.parse_row('Alpha', 'an agonite ingot (deed page 7, Metal - 3V 98Q) (register)')
      ]

      gui.export_rows('Alpha', rows, described_class::EXPORT_COLUMNS)

      path = Dir[File.join(dir, 'inventory-alpha-*.csv')].first
      expect(File.read(path)).to eq(<<~CSV)
        Character,Source,Item,Container,Location,Nested,Worn,Note,Stored row
        Alpha,Carried & Worn,"a ""lucky"" coin, worn smooth",a red pouch,,no,no,,"a ""lucky"" coin, worn smooth (in container - a red pouch) (character)"
        Alpha,Deed Register,an agonite ingot,,,no,no,"page 7, Metal - 3V 98Q","an agonite ingot (deed page 7, Metal - 3V 98Q) (register)"
      CSV
      expect(gui.instance_variable_get(:@status_lines).last).to eq(['Exported 2 rows to', gui.file_uri(path), path])
    end
  end
end

RSpec.describe InventoryManagerWebGui do
  # Records the component tree a render declares, the way Lich's TreeBuilder
  # is driven: nested blocks are evaluated with the builder as self, so a
  # render that reached for the GUI's own state from inside one would fail.
  let(:builder_class) do
    Class.new do
      attr_reader :root, :submissions

      def initialize
        @root = { type: :page, props: {}, on: {}, children: [], cid: 'page' }
        @stack = [@root]
        @submissions = {}
      end

      %i[stack columns text_input select button checkbox group table text scroll].each do |type|
        define_method(type) do |**props, &block|
          parent = @stack.last
          node = { type: type, props: props.except(:on), on: props.fetch(:on, {}), children: [],
                   cid: "#{parent[:cid]}/#{type}:#{props[:key] || parent[:children].length}" }
          parent[:children] << node
          if block
            @stack << node
            instance_exec(self, &block)
            @stack.pop
          end
          Struct.new(:cid).new(node[:cid])
        end
      end

      def submit(terminal, inputs)
        @submissions[terminal.cid] = inputs.map(&:cid)
      end

      def nodes(node = @root)
        [node] + node[:children].flat_map { |child| nodes(child) }
      end

      def find(key)
        nodes.find { |node| node[:props][:key] == key }
      end
    end
  end

  let(:manager) { Object.new }
  let(:gui) do
    described_class.new('data/inventory.yaml', 'version', manager).tap do |g|
      g.instance_variable_set(:@rows, [
                                InventoryManagerGui.parse_row('Alpha', 'a leather backpack (worn) (character)'),
                                InventoryManagerGui.parse_row('Alpha', 'a red pouch (in container - a leather backpack) (character)'),
                                InventoryManagerGui.parse_row('Beta', 'a sack (in vault) (vault)')
                              ])
      g.synchronize { g.redraw_view }
    end
  end

  def render(gui)
    builder_class.new.tap { |builder| gui.render(builder) }
  end

  before { allow(DRC).to receive(:message) }

  describe '.table_rows' do
    let(:tree) do
      t = InventoryManagerGui::TreeRow
      [t.new('r1', nil, 'Alpha', '2 items', 'character', ''),
       t.new('r2', 'r1', 'Carried & Worn', '2 items', 'source', ''),
       t.new('r3', 'r2', 'a leather backpack', 'container', 'container', 'a leather backpack'),
       t.new('r4', 'r3', 'a red pouch', '', 'item', 'a red pouch')]
    end

    it 'expands only the characters when idle, everything while searching' do
      expect(described_class.table_rows(tree, :default, '').select { |r| r[:expanded] }.map { |r| r[:key] }).to eq(['r1'])
      expect(described_class.table_rows(tree, :default, 'pouch').select { |r| r[:expanded] }.map { |r| r[:key] }).to eq(%w[r1 r2 r3])
    end

    it 'follows Expand all and Collapse all, and never marks a leaf expanded' do
      expect(described_class.table_rows(tree, :all, '').select { |r| r[:expanded] }.map { |r| r[:key] }).to eq(%w[r1 r2 r3])
      expect(described_class.table_rows(tree, :none, 'pouch').none? { |r| r[:expanded] }).to be(true)
    end

    it 'maps each tree row to a keyed table row with string cells' do
      expect(described_class.table_rows(tree, :none, '').last).to eq(key: 'r4', parent: 'r3', cells: { 'item' => 'a red pouch', 'details' => '' })
    end

    it 'stops at the contract row bound' do
      stub_const('InventoryManagerWebGui::MAX_TABLE_ROWS', 3)

      expect(described_class.table_rows(tree, :default, '').map { |r| r[:key] }).to eq(%w[r1 r2 r3])
    end

    it 'stops at the byte budget, keeping whole rows' do
      budget = tree.first(2).sum { |t| described_class.row_bytes(t) }
      stub_const('InventoryManagerWebGui::TABLE_BYTE_BUDGET', budget + 1)

      expect(described_class.table_rows(tree, :default, '').map { |r| r[:key] }).to eq(%w[r1 r2])
    end

    it 'keeps 10,000 rows of long item names inside the 2 MiB message budget' do
      long = "a #{'very ' * 30}long etched animite war hammer (closed)"
      rows = Array.new(20_000) { |i| InventoryManagerGui::TreeRow.new("r#{i + 1}", i.zero? ? nil : 'r1', long, 'in a weathered leather backpack, worn', 'item', long) }

      table = described_class.table_rows(rows, :all, '')

      expect(table.length).to be <= described_class::MAX_TABLE_ROWS
      expect(JSON.generate(table).bytesize).to be < 2 * 1024 * 1024
    end
  end

  describe '#redraw_view' do
    it 'notes in the status line when the table was cut' do
      stub_const('InventoryManagerWebGui::MAX_TABLE_ROWS', 2)

      gui.synchronize { gui.redraw_view }

      expect(gui.snapshot[:status]).to eq('3 items across 2 characters -- showing the first 2 of 7 lines, search or pick a character to narrow it')
    end

    it 'keeps the cut notice after a scan outcome or any other status message' do
      stub_const('InventoryManagerWebGui::MAX_TABLE_ROWS', 2)
      allow(gui).to receive(:refresh)
      allow(gui).to receive(:load_rows)
      notice = 'showing the first 2 of 7 lines, search or pick a character to narrow it'

      gui.scan_finished({ label: 'Tickets and currency' }, :done, 0)
      expect(gui.snapshot[:status]).to eq("Finished: Tickets and currency -- #{notice}")

      gui.show_status('Select an item first.')
      expect(gui.snapshot[:status]).to eq("Select an item first. -- #{notice}")
    end

    it 'drops the cut notice once the table fits again' do
      stub_const('InventoryManagerWebGui::MAX_TABLE_ROWS', 2)
      gui.synchronize { gui.redraw_view }
      stub_const('InventoryManagerWebGui::MAX_TABLE_ROWS', 10_000)

      gui.synchronize { gui.redraw_view }
      gui.show_status('Select an item first.')

      expect(gui.snapshot[:status]).to eq('Select an item first.')
    end

    it 'drops a filter on a character that is no longer in the database' do
      gui.character_changed('Gamma')

      expect(gui.snapshot[:character]).to eq(InventoryManagerGui::ALL_CHARACTERS)
    end
  end

  describe '#render' do
    it 'declares the controls, the tree and the status line from state' do
      builder = render(gui)
      table = builder.nodes.find { |node| node[:type] == :table }

      expect(builder.find('search')[:props]).to include(value: '', change_mode: :input, search: true)
      expect(builder.find('character')[:props][:options].map { |o| o[:value] }).to eq(['All characters', 'Alpha', 'Beta'])
      expect(builder.find('nest')[:props][:checked]).to be(true)
      expect(table[:props]).to include(key: "tree-#{gui.snapshot[:revision]}", selection: :single, search_column: 'item')
      expect(table[:props][:rows].map { |r| r[:cells]['item'] }).to include('Alpha', 'Carried & Worn', 'a leather backpack', 'a red pouch', 'Beta')
      expect(table[:on].keys).to contain_exactly(:selection_change, :row_activate, :row_toggle)
      expect(builder.find('status')[:props][:content]).to eq('3 items across 2 characters')
      expect(builder.find('open-export')[:props][:hidden]).to be(true)
      expect(builder.find('tree-box')[:props][:context_menu]).to eq('item-menu')
      expect(builder.find('item-menu')[:children].map { |c| c[:props][:key] }).to eq(%w[menu-wiki menu-copy])
      expect(builder.nodes.none? { |node| node[:props][:key].to_s.start_with?('copied-') }).to be(true)
    end

    it 'disables Scan while scans run, and without a manager' do
      gui.scans_queued
      expect(render(gui).find('scan')[:props][:disabled]).to be(true)

      without = described_class.new('data/inventory.yaml', 'version', nil)
      expect(render(without).find('scan')[:props][:disabled]).to be(true)
    end

    it 'shows Open file beside the exported path' do
      gui.show_status_link('Exported 3 rows to', 'file:///tmp/x.csv', '/tmp/x.csv')

      builder = render(gui)

      expect(builder.find('open-export')[:props][:hidden]).to be(false)
      expect(builder.find('status')[:props][:content]).to eq('Exported 3 rows to /tmp/x.csv')
    end

    it 'shows the name in a read-only box when no clipboard tool takes it' do
      allow(gui).to receive(:copy_via_os).and_return(false)
      gui.copy_to_clipboard('a red pouch')

      builder = render(gui)

      expect(builder.nodes.find { |node| node[:props][:key].to_s.start_with?('copied-') }[:props]).to include(value: 'a red pouch', read_only: true)
      expect(builder.find('status')[:props][:content]).to eq('Copy the name from the box below the list.')
      expect(DRC).to have_received(:message).with('Item name: a red pouch')
    end

    it 're-keys the table when the search changes, so the default expansion applies' do
      before = render(gui).nodes.find { |node| node[:type] == :table }[:props][:key]
      render(gui).find('search')[:on][:change].call(Struct.new(:payload).new({ value: 'pouch' }))
      table = render(gui).nodes.find { |node| node[:type] == :table }

      expect(table[:props][:key]).not_to eq(before)
      expect(table[:props][:rows].map { |r| r[:cells]['item'] }).to eq(['Alpha', 'Carried & Worn', 'a leather backpack', 'a red pouch'])
    end
  end

  describe 'selection, lookup and copy' do
    let(:event) { Struct.new(:payload) }

    before { allow(gui).to receive(:refresh) }

    it 'looks up the row selected in the current table only' do
      builder = render(gui)
      table = builder.nodes.find { |node| node[:type] == :table }
      pouch = table[:props][:rows].find { |r| r[:cells]['item'] == 'a red pouch' }
      allow(gui).to receive(:open_uri)

      table[:on][:selection_change].call(event.new({ rows: [pouch[:key]] }))
      builder.find('menu-wiki')[:on][:activate].call(event.new({}))

      expect(gui).to have_received(:open_uri).with("#{InventoryManagerGui::WIKI_SEARCH}red%20pouch")

      gui.search_changed('sack')
      table[:on][:selection_change].call(event.new({ rows: [pouch[:key]] }))
      expect(gui.selected_term).to eq('')
    end

    it 'forgets the selection when Expand all or Collapse all replaces the table' do
      [true, false].each do |expanded|
        pouch = gui.snapshot[:rows].find { |r| r[:cells]['item'] == 'a red pouch' }
        gui.row_selected(pouch[:key], gui.snapshot[:revision])
        expect(gui.selected_term).to eq('a red pouch')

        gui.expand_all(expanded)

        expect(gui.selected_term).to eq('')
      end
    end

    it 'copies through the system clipboard tool when there is one' do
      allow(gui).to receive(:copy_via_os).and_return(true)

      gui.copy_to_clipboard('a red pouch')

      expect(DRC).to have_received(:message).with('Copied: a red pouch')
      expect(gui.snapshot[:copied]).to be_nil
    end
  end

  describe 'Scan' do
    let(:future) do
      Class.new do
        attr_reader :callbacks

        def initialize = @callbacks = []
        def then(&block) = @callbacks << block
      end.new
    end
    let(:modal) { {} }

    before do
      opened = modal
      handed = future
      stub_const('Lich::API', Module.new do
        define_singleton_method(:webui_modal) do |**options, &content|
          opened[options[:id]] = options.merge(content: content)
          handed
        end
        define_singleton_method(:webui_refresh) { |_page| nil }
      end)
      allow(gui).to receive(:refresh)
    end

    it 'only queues from the dialog; the save methods run later on the script thread' do
      render(gui).find('scan')[:on][:activate].call(nil)
      options = modal.fetch(InventoryManagerWebGui::SCAN_DIALOG_ID)
      dialog = builder_class.new
      terminal = Struct.new(:cid).new('dialog')
      dialog.instance_exec(dialog, terminal, &options[:content])
      picked = dialog.submissions['dialog'].select { |cid| cid.include?('add_current_inv') || cid.include?('add_ticket') }
      submission = Object.new.tap { |s| s.define_singleton_method(:fetch) { |cid, &fallback| picked.include?(cid) || (fallback ? false : raise(KeyError)) } }
      resolved = nil
      done = Object.new.tap { |d| d.define_singleton_method(:resolve) { |button:| resolved = button } }
      ran = []
      allow(manager).to receive(:add_current_inv) { ran << :add_current_inv }
      allow(manager).to receive(:add_ticket) { ran << :add_ticket }

      options[:on_response].call(Struct.new(:payload, :submission).new({ button: 'run' }, submission), done)
      future.callbacks.each { |callback| callback.call(Struct.new(:button, :reason).new(resolved, nil)) }

      expect(resolved.map { |scan| scan[:method] }).to eq(%i[add_current_inv add_ticket])
      expect(ran).to be_empty
      expect(render(gui).find('scan')[:props][:disabled]).to be(true)

      allow(gui).to receive(:load_rows)
      gui.perform_scan(gui.next_job)
      gui.perform_scan(gui.next_job)

      expect(ran).to eq(%i[add_current_inv add_ticket])
      expect(render(gui).find('scan')[:props][:disabled]).to be(false)
      expect(gui.snapshot[:status]).to eq('Finished: Tickets and currency')
    end

    it 're-enables Scan when the only queued scan finishes before queue_scans returns' do
      scan = InventoryManagerGui::SCANS.first
      window = gui
      jobs = window.instance_variable_get(:@jobs)
      allow(window).to receive(:load_rows)
      # The script thread takes the job and finishes it the moment it is pushed,
      # before the window thread gets past the push.
      jobs.define_singleton_method(:<<) do |job|
        super(job)
        taken = pop(true)
        window.scan_finished(taken, :done, size)
        self
      end

      gui.queue_scans([scan])

      expect(jobs).to be_empty
      expect(render(gui).find('scan')[:props][:disabled]).to be(false)
    end

    it 'queues nothing when the dialog is cancelled or closed' do
      render(gui).find('scan')[:on][:activate].call(nil)
      future.callbacks.each { |callback| callback.call(Struct.new(:button, :reason).new(nil, :cancelled)) }

      expect(gui.next_job).to be_nil
      expect(gui.claim_dialog(InventoryManagerWebGui::SCAN_DIALOG_ID)).to be(true)
    end

    it 'opens one scan dialog at a time' do
      button = render(gui).find('scan')[:on][:activate]
      button.call(nil)
      modal.clear
      button.call(nil)

      expect(modal).to be_empty
    end
  end

  describe '#run' do
    let(:calls) { [] }
    let(:page) { Struct.new(:window_geometry).new({ width: 900, height: 600, position: [10, 20] }) }
    let(:settings) { { 'gui_width' => 800, 'gui_height' => 500, 'gui_position' => [1, 2] } }

    before do
      log = calls
      handed = page
      stub_const('CharSettings', settings)
      stub_const('Lich::API', Module.new do
        define_singleton_method(:webui_page) { |**options, &_render| log << [:page, options[:owner], options[:props].slice(:size, :position), options[:on].keys] && handed }
        define_singleton_method(:webui_refresh) { |_page| log << :refresh }
        define_singleton_method(:webui_start) { log << :start }
        define_singleton_method(:webui_open) do |page:|
          log << :open
          !page.nil?
        end
      end)
      stub_const('Lich::WebUI', Module.new { define_singleton_method(:close) { |_page| log << :close } })
      allow(gui).to receive(:load_rows)
    end

    it 'renders, starts and opens in that order, owned by the script, and closes the page at the end' do
      allow(gui).to receive(:process_jobs) { gui.window_closed }

      gui.run

      expect(calls.first).to eq([:page, Script.current, { size: [800, 500], position: [1, 2] }, %i[close configure]])
      expect(calls.drop(1)).to eq(%i[refresh start open close])
    end

    it 'keeps the window geometry in CharSettings when the window closes' do
      allow(gui).to receive(:process_jobs) { gui.window_closed }

      gui.run

      expect(settings).to eq('gui_width' => 900, 'gui_height' => 600, 'gui_position' => [10, 20])
    end

    it 'closes the page even when the window would not open' do
      log = calls
      Lich::API.define_singleton_method(:webui_open) do |page:|
        log << :open
        page.nil?
      end

      gui.run

      expect(calls.drop(1)).to eq(%i[refresh start open close])
      expect(DRC).to have_received(:message).with('inventory-manager: could not open the GUI window.')
    end
  end
end
