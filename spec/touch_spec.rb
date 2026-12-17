require 'spec_helper'

# touch.lic is an empath healing window. The game loop and the windows need
# the live runtime, so these specs cover the pure pieces they are built on --
# the TOUCH / PERCEIVE HEALTH parser, the per-patient wound model, the command
# builder that turns a click into TAKE / LINK / spell actions, and the figure
# layout both windows draw -- plus which window a Lich gets, and the WebUI
# window's page and callbacks against stand-ins for Lich's WebUI (dr-scripts
# CI has no lich-5 WebUI code).
describe 'touch.lic' do
  before(:all) do
    load_lic_class('touch.lic', 'TouchParser')
    load_lic_class('touch.lic', 'TouchPatient')
    load_lic_class('touch.lic', 'TouchCommands')
    load_lic_module('touch.lic', 'TouchFigure')
  end

  let(:link_line) { 'You sense a successful empathic link has been forged between you and Navesi.' }

  describe 'TouchParser' do
    subject(:parser) { TouchParser.new }

    def wounds_from(*lines)
      ([link_line] + lines).flat_map { |line| parser.feed(line) }.select { |event| event.first == :wound }
    end

    it 'opens a fresh tab for the patient named in the empathic link' do
      expect(parser.feed(link_line)).to eq([[:patient, 'Navesi'], [:reset, 'Navesi']])
      expect(parser.patient).to eq('Navesi')
    end

    it 'ignores wound lines that are not part of TOUCH output' do
      expect(parser.feed('Wounds to the HEAD:')).to eq([])
      expect(parser.feed('Fresh External:  light scratches -- negligible')).to eq([])
    end

    it 'reads each wound with its body part, type and severity' do
      events = wounds_from(
        'Wounds to the RIGHT LEG:',
        'Fresh External:  cuts and bruises about the right leg -- more than minor',
        'Scars Internal:  an occasional twitch in the right leg -- insignificant'
      )

      expect(events).to eq([
                             [:wound, 'Navesi', :fresh_external, :right_leg, 4],
                             [:wound, 'Navesi', :scar_internal, :right_leg, 1]
                           ])
    end

    it 'does not read "very harmful" as "harmful"' do
      events = wounds_from('Wounds to the CHEST:', 'Fresh External:  deep slashes across the chest -- very harmful')

      expect(events.first.last).to eq(6)
    end

    it 'prefers the (n/13) level when the game shows one' do
      events = wounds_from('Wounds to the NECK:', 'Fresh Internal:  a swollen neck -- devastating (12/13)')

      expect(events.first.last).to eq(12)
    end

    it 'reads "insignificant to negligible" as level 1' do
      events = wounds_from('Wounds to the BACK:', 'Scars External:  faint scars -- insignificant to negligible')

      expect(events.first.last).to eq(1)
    end

    it 'skips wounds listed under a body part it does not know' do
      expect(wounds_from('Wounds to the WINGS:', 'Fresh External:  torn feathers -- minor')).to eq([])
    end

    it 'reads the remaining-vitality line' do
      parser.feed(link_line)

      expect(parser.feed('(Navesi has 55% vitality remaining.)')).to eq([[:vitality, 'Navesi', 55]])
    end

    it 'turns a vitality-loss line into the vitality left' do
      parser.feed(link_line)

      expect(parser.feed('Navesi is suffering from a moderate loss of vitality (38%).')).to eq([[:vitality, 'Navesi', 62]])
    end

    it 'counts each poison line' do
      parser.feed(link_line)
      parser.feed('Navesi has a mild case of Hydra poison.')

      expect(parser.feed('Navesi is having trouble breathing from Cyanide poison!')).to eq([[:poison, 'Navesi', 2]])
    end

    it 'flags disease' do
      parser.feed(link_line)

      expect(parser.feed('Navesi has a dormant infection.')).to eq([[:disease, 'Navesi']])
    end

    it 'counts lines about the patient by pronoun or possessive' do
      parser.feed(link_line)

      expect(parser.feed('His body is covered in open oozing sores.')).to eq([[:disease, 'Navesi']])
      expect(parser.feed("Navesi's wounds are infected.")).to eq([[:disease, 'Navesi']])
      expect(parser.feed('He feels somewhat tired and seems to be having trouble breathing.')).to eq([[:poison, 'Navesi', 1]])
    end

    # Mahtra's review: chat or thoughts arriving mid-TOUCH set P and D.
    it 'ignores chat and thoughts that arrive inside a TOUCH' do
      parser.feed(link_line)

      expect(parser.feed('[General]-Jim: "anyone have a disease cure? im poisoned"')).to eq([])
      expect(parser.feed('Jim says, "I think I am poisoned."')).to eq([])
      expect(parser.feed('Your mind hears Jim thinking, "gangrene again?"')).to eq([])
    end

    # Real PERCEIVE HEALTH SELF lines, from lich-5's common_healing_spec.
    it 'reads poison and disease on the Self tab' do
      parser.feed('Your injuries include...')

      expect(parser.feed('You have a mildly poisoned right leg.')).to eq([[:poison, 'Self', 1]])
      expect(parser.feed('You feel somewhat tired and seem to be having trouble breathing.')).to eq([[:poison, 'Self', 2]])
      expect(parser.feed('Your wounds are infected.')).to eq([[:disease, 'Self']])
      expect(parser.feed('You have a dormant infection.')).to eq([[:disease, 'Self']])
      expect(parser.feed('Your body is covered in open oozing sores.')).to eq([[:disease, 'Self']])
    end

    it 'ignores quoted chat on the Self tab even when it starts with You or Your' do
      parser.feed('Your injuries include...')

      expect(parser.feed('Your mind hears Jim thinking, "im poisoned"')).to eq([])
      expect(parser.feed('You hear Jim say, "that disease again?"')).to eq([])
    end

    it 'flags a dead patient' do
      parser.feed(link_line)

      expect(parser.feed('He is dead.')).to eq([[:dead, 'Navesi']])
    end

    it 'starts a Self tab from PERCEIVE HEALTH SELF' do
      expect(parser.feed('Your injuries include...')).to eq([[:patient, 'Self'], [:reset, 'Self']])
      expect(parser).to be_parsing
    end

    it 'clears the Self tab when there is nothing to perceive' do
      line = 'You close your eyes, centering your thoughts on your own life essence, but feel only an aching emptiness.'

      expect(parser.feed(line)).to eq([[:patient, 'Self'], [:reset, 'Self']])
      expect(parser).not_to be_parsing
    end

    it 'stops reading at the prompt' do
      parser.feed(link_line)
      parser.finish

      expect(parser.feed('Navesi has a dormant infection.')).to eq([])
    end

    it 'stops reading at Roundtime' do
      parser.feed(link_line)
      parser.feed('Roundtime: 1 sec.')

      expect(parser.feed('(Navesi has 55% vitality remaining.)')).to eq([])
    end

    it 'restarts poison counting for each new TOUCH' do
      parser.feed(link_line)
      parser.feed('Navesi has a mild case of Hydra poison.')
      parser.finish
      parser.feed(link_line)

      expect(parser.feed('Navesi has a mild case of Hydra poison.')).to eq([[:poison, 'Navesi', 1]])
    end

    it 'accepts extra link messages from touch_link_patterns' do
      custom = TouchParser.new(['Your hand tingles as you link with {name}.'])

      expect(custom.feed('Your hand tingles as you link with Tenuk.')).to eq([[:patient, 'Tenuk'], [:reset, 'Tenuk']])
      expect(custom.feed(link_line).first).to eq([:patient, 'Navesi'])
    end

    it 'ignores a link pattern without {name}' do
      expect(TouchParser.pattern_to_regex('You feel a link.')).to be_nil
    end

    it 'still knows the standard link message when touch_link_patterns is missing or malformed' do
      [nil, 'not a list', [nil, 42, { 'x' => 1 }]].each do |setting|
        expect(TouchParser.new(setting).feed(link_line).first).to eq([:patient, 'Navesi'])
      end
    end
  end

  describe 'TouchPatient' do
    subject(:patient) { TouchPatient.new('Navesi') }

    it 'starts unhurt' do
      expect(patient.vitality).to eq(100)
      expect(patient.wound_list).to eq([])
    end

    it 'lists wounds worst first, keeping perceive order for ties' do
      patient.apply([:wound, 'Navesi', :fresh_external, :head, 3])
      patient.apply([:wound, 'Navesi', :fresh_external, :chest, 9])
      patient.apply([:wound, 'Navesi', :scar_external, :neck, 3])

      expect(patient.wound_list).to eq([
                                         [:fresh_external, :chest, 9],
                                         [:fresh_external, :head, 3],
                                         [:scar_external, :neck, 3]
                                       ])
    end

    it 'forgets everything on reset' do
      patient.apply([:wound, 'Navesi', :fresh_external, :head, 3])
      patient.apply([:poison, 'Navesi', 2])
      patient.apply([:disease, 'Navesi'])
      patient.apply([:reset, 'Navesi'])

      expect([patient.wound_list, patient.poison, patient.disease]).to eq([[], 0, false])
    end

    it 'hands out a snapshot later wounds do not change' do
      snapshot = patient.snapshot
      patient.apply([:wound, 'Navesi', :fresh_external, :head, 3])

      expect(snapshot[:wounds][:fresh_external]).to eq({})
    end
  end

  # touch_self_spells is optional fine-tuning; the script carries its own
  # defaults so an older base.yaml (no setting at all) still casts.
  describe 'Touch.spell_settings' do
    before(:all) { load_lic_class('touch.lic', 'Touch') }

    it 'has nothing to override when the setting is missing' do
      expect(Touch.spell_settings(nil)).to eq({})
    end

    it 'ignores a setting that is not a hash' do
      expect(Touch.spell_settings(%w[hw hs])).to eq({})
    end

    it 'keeps only the values given, for the defaults to fill in the rest' do
      spells = Touch.spell_settings('hw' => { 'mana' => 10 })

      expect(Touch::DEFAULT_SPELL.merge(spells['hw'])).to eq('mana' => 10)
    end

    it 'drops values that are not usable numbers' do
      spells = Touch.spell_settings('hw' => { 'mana' => 'ten', 'prep_time' => -1 }, 'hs' => 'lots', 'vh' => { 'mana' => 0 })

      expect(spells).to eq('hw' => {}, 'vh' => {})
    end

    it 'accepts symbol and upper-case keys' do
      expect(Touch.spell_settings(HW: { mana: 12, prep_time: 2.5 })).to eq('hw' => { 'mana' => 12, 'prep_time' => 2.5 })
    end
  end

  # The script reads raw game XML from a DownstreamHook so its own fput calls
  # cannot swallow TOUCH output; this is the XML-to-parser step.
  describe 'Touch#drain_lines' do
    before(:all) { load_lic_class('touch.lic', 'Touch') }

    let(:touch) do
      instance = Touch.allocate
      instance.instance_variable_set(:@lines, Thread::Queue.new)
      instance.instance_variable_set(:@parser, TouchParser.new)
      instance.instance_variable_set(:@patients, {})
      allow(instance).to receive(:publish)
      # Lich's strip_xml for a balanced line: drop the tags, keep all text.
      allow(instance).to receive(:strip_xml) do |line, **|
        text = line.gsub(/<[^>]+>/, '').gsub('&gt;', '>').gsub('&lt;', '<')
        text.strip.empty? ? nil : text
      end
      instance
    end

    def drain(*raw_lines)
      raw_lines.each { |raw| touch.instance_variable_get(:@lines) << raw }
      touch.send(:drain_lines)
      touch.instance_variable_get(:@patients)
    end

    it 'reads a link that arrives on the same line as the previous prompt' do
      patients = drain(
        %(<prompt time="1">&gt;</prompt>You sense a successful empathic link has been forged between you and <a exist="1" noun="Navesi">Navesi</a>.\r\n),
        "Wounds to the HEAD:\r\n",
        "Fresh External:  light scratches -- negligible\r\n"
      )

      expect(patients['Navesi'].wound_list).to eq([[:fresh_external, :head, 2]])
    end

    it 'stops at the prompt so later lines are not credited to the patient' do
      patients = drain(
        "#{link_line}\r\n",
        %(<prompt time="1">&gt;</prompt>\r\n),
        "Navesi has a dormant infection.\r\n"
      )

      expect(patients['Navesi'].disease).to be false
    end

    # Regression: the first in-game test opened the tab but drew no wounds,
    # because a home-grown stream filter dropped the wound block. This is the
    # live output, indented as the game sends it.
    it 'reads the wound block of a real TOUCH' do
      patients = drain(
        "You touch Pazzlen.\r\n",
        "You sense a successful empathic link has been forged between you and Pazzlen.\r\n",
        "Pazzlen's injuries include...\r\n",
        "Wounds to the HEAD:\r\n",
        "  Fresh External:  cuts and bruises about the head -- more than minor\r\n",
        "  Fresh Internal:  a deeply bruised head -- very harmful\r\n",
        "Wounds to the LEFT ARM:\r\n",
        "  Fresh External:  light scratches -- insignificant\r\n",
        "(Pazzlen has 100% vitality remaining.)\r\n"
      )

      expect(patients['Pazzlen'].wound_list).to eq([
                                                     [:fresh_internal, :head, 6],
                                                     [:fresh_external, :head, 4],
                                                     [:fresh_external, :left_arm, 1]
                                                   ])
    end

    it 'keeps wound lines the game wraps in a stream' do
      patients = drain(
        "#{link_line}\r\n",
        %(<pushStream id="percWindow"/>Wounds to the CHEST:\r\n),
        "  Fresh External:  deep slashes across the chest -- very harmful<popStream/>\r\n"
      )

      expect(patients['Navesi'].wound_list).to eq([[:fresh_external, :chest, 6]])
    end

    it 'reads every line when Lich hands back a joined multi-line stream' do
      joined = "Wounds to the NECK:\r\n  Scars External:  a tiny scar -- negligible\r\n"
      allow(touch).to receive(:strip_xml) { |line, **| line.include?('<buffered/>') ? joined : line }

      patients = drain("#{link_line}\r\n", "<buffered/>\r\n")

      expect(patients['Navesi'].wound_list).to eq([[:scar_external, :neck, 2]])
    end

    it 'tells the window which patient to bring forward' do
      drain("#{link_line}\r\n")

      expect(touch).to have_received(:publish).with({ 'Navesi' => true })
    end
  end

  describe 'TouchCommands' do
    let(:defaults) do
      { include_internal: true, include_scars: true, quick: false, half_on_major: false, leave_bleeders: false, click_amount: 'all' }
    end

    def commands(actions)
      actions.map(&:last)
    end

    describe '.touch' do
      it 'touches a patient' do
        expect(TouchCommands.touch('Navesi')).to eq([[:command, 'touch Navesi']])
      end

      it 'perceives your own health for Self' do
        expect(TouchCommands.touch('Self')).to eq([[:command, 'perceive health self']])
      end
    end

    describe '.take_wound' do
      # The order TAKE prints when typed alone: area, amount, QUICK, INTERNAL, SCAR.
      it "names internal scars, in the game's order" do
        expect(TouchCommands.take_wound('Navesi', :scar_internal, :left_arm, 'half', quick: true))
          .to eq([[:command, 'take Navesi left arm half quick internal scar']])
      end

      it 'takes all of it for "all"' do
        expect(TouchCommands.take_wound('Navesi', :fresh_external, :head, 'all'))
          .to eq([[:command, 'take Navesi head']])
      end

      it 'casts Heal Wounds or Heal Scars at the area on Self, naming the layer' do
        expect(TouchCommands.take_wound('Self', :fresh_external, :right_hand)).to eq([[:spell, 'hw', 'right hand external']])
        expect(TouchCommands.take_wound('Self', :scar_external, :right_hand)).to eq([[:spell, 'hs', 'right hand external']])
        expect(TouchCommands.take_wound('Self', :fresh_internal, :chest)).to eq([[:spell, 'hw', 'chest internal']])
        expect(TouchCommands.take_wound('Self', :scar_internal, :chest)).to eq([[:spell, 'hs', 'chest internal']])
      end
    end

    describe '.click_wound' do
      it 'takes half of a wound past very damaging with Half On Major' do
        actions = TouchCommands.click_wound('Navesi', :fresh_external, :chest, 9, defaults.merge(half_on_major: true))

        expect(commands(actions)).to eq(['take Navesi chest half'])
      end

      it 'takes all of a lesser wound with Half On Major' do
        actions = TouchCommands.click_wound('Navesi', :fresh_external, :chest, 7, defaults.merge(half_on_major: true))

        expect(commands(actions)).to eq(['take Navesi chest'])
      end

      it 'takes the amount picked under Left-Click Takes' do
        %w[part half most].each do |amount|
          actions = TouchCommands.click_wound('Navesi', :scar_internal, :neck, 3, defaults.merge(click_amount: amount, quick: true))

          expect(commands(actions)).to eq(["take Navesi neck #{amount} quick internal scar"])
        end
      end

      it 'lets a picked amount win over Half On Major' do
        options = defaults.merge(click_amount: 'most', half_on_major: true)

        expect(commands(TouchCommands.click_wound('Navesi', :fresh_external, :chest, 9, options))).to eq(['take Navesi chest most'])
      end

      it 'takes all of it when the amount is missing or unknown' do
        [nil, 'everything'].each do |amount|
          actions = TouchCommands.click_wound('Navesi', :fresh_external, :chest, 4, defaults.merge(click_amount: amount))

          expect(commands(actions)).to eq(['take Navesi chest'])
        end
      end

      it 'still casts on Self whatever the amount' do
        actions = TouchCommands.click_wound('Self', :fresh_external, :chest, 4, defaults.merge(click_amount: 'part'))

        expect(actions).to eq([[:spell, 'hw', 'chest external']])
      end

      # Mahtra's review: a plain CAST <area> heals externals first, so a click
      # on an internal wound has to say internal to reach it.
      it 'casts at the internal layer when an internal wound is clicked on Self' do
        expect(TouchCommands.click_wound('Self', :fresh_internal, :chest, 6, defaults)).to eq([[:spell, 'hw', 'chest internal']])
      end

      it 'halves a very damaging wound (8/13) with Half On Major, as Genie Crutch did' do
        actions = TouchCommands.click_wound('Navesi', :fresh_external, :chest, 8, defaults.merge(half_on_major: true))

        expect(commands(actions)).to eq(['take Navesi chest half'])
      end
    end

    describe '.take_condition' do
      it 'takes vitality, poison and disease from a patient' do
        quick = defaults.merge(quick: true)

        expect(commands(TouchCommands.take_condition('Navesi', 'vitality', quick))).to eq(['take Navesi vitality quick'])
        expect(commands(TouchCommands.take_condition('Navesi', 'poison', quick))).to eq(['take Navesi quick poison'])
        expect(commands(TouchCommands.take_condition('Navesi', 'disease', defaults))).to eq(['take Navesi disease'])
      end

      it 'casts the matching spell on Self' do
        expect(TouchCommands.take_condition('Self', 'poison', defaults)).to eq([[:spell, 'fp', nil]])
      end
    end

    describe '.take_all' do
      let(:wounds) do
        [[:fresh_external, :chest, 9], [:fresh_internal, :head, 4], [:scar_external, :neck, 2]]
      end

      # Mahtra's review: the tab must redraw after the TAKE, not only before it.
      it 'takes everything between a touch for the link and one to redraw' do
        expect(commands(TouchCommands.take_all('Navesi', wounds, defaults)))
          .to eq(['touch Navesi', 'take Navesi everything', 'touch Navesi'])
      end

      it 'leaves bleeders past harmful, then takes the scars of what it took' do
        actions = TouchCommands.take_all('Navesi', wounds, defaults.merge(leave_bleeders: true))

        expect(commands(actions)).to eq([
                                          'take Navesi head internal',
                                          'take Navesi neck scar',
                                          'take Navesi head internal scar',
                                          'touch Navesi'
                                        ])
      end

      it 'skips internal wounds and scars when those options are off' do
        options = defaults.merge(include_internal: false, include_scars: false)

        expect(commands(TouchCommands.take_all('Navesi', wounds, options))).to eq(['take Navesi chest', 'touch Navesi'])
      end

      it 'never sends the same TAKE twice' do
        repeated = [[:fresh_external, :chest, 3], [:scar_external, :chest, 3]]
        actions = TouchCommands.take_all('Navesi', repeated, defaults.merge(quick: true, half_on_major: true))

        expect(commands(actions)).to eq(['take Navesi chest quick', 'take Navesi chest quick scar', 'touch Navesi'])
      end

      it 'takes whole wounds whatever Left-Click Takes is set to' do
        options = defaults.merge(leave_bleeders: true, include_scars: false, click_amount: 'part')

        expect(commands(TouchCommands.take_all('Navesi', wounds, options))).to eq(['take Navesi head internal', 'touch Navesi'])
      end

      it 'heals internal and external wounds on Self, each at its own layer' do
        expect(TouchCommands.take_all('Self', wounds, defaults))
          .to eq([[:spell, 'hw', 'chest external'], [:spell, 'hw', 'head internal'], [:spell, 'hs', 'neck external']])
      end

      # Mahtra's review: with only internal wounds, All on Self did nothing.
      it 'still casts on Self when the only wounds are internal' do
        expect(TouchCommands.take_all('Self', [[:fresh_internal, :chest, 6]], defaults)).to eq([[:spell, 'hw', 'chest internal']])
      end
    end

    describe '.take_minor' do
      it 'takes only wounds below harmful, touching before and after' do
        wounds = [[:fresh_external, :chest, 9], [:fresh_external, :head, 4]]

        expect(commands(TouchCommands.take_minor('Navesi', wounds, defaults))).to eq(['touch Navesi', 'take Navesi head', 'touch Navesi'])
      end

      it 'on Self, casts once per part and layer' do
        wounds = [[:fresh_external, :head, 3], [:fresh_internal, :head, 3], [:fresh_external, :head, 2]]

        expect(TouchCommands.take_minor('Self', wounds, defaults))
          .to eq([[:spell, 'hw', 'head external'], [:spell, 'hw', 'head internal']])
      end
    end

    describe '.link' do
      it 'links Hodierna on top of a persistent link' do
        expect(commands(TouchCommands.link('Navesi', 'hodierna')))
          .to eq(['touch Navesi', 'link Navesi persistent', 'link Navesi hodierna'])
      end
    end

    describe '.link_take' do
      it 'takes part of everything, touching before and after' do
        expect(commands(TouchCommands.link_take('Navesi', 'part', defaults.merge(quick: true))))
          .to eq(['touch Navesi', 'take Navesi everything part quick', 'touch Navesi'])
      end
    end

    describe '.break_link' do
      it 'breaks a link to a patient but never to yourself' do
        expect(TouchCommands.break_link('Navesi')).to eq([[:command, 'break Navesi']])
        expect(TouchCommands.break_link('Self')).to eq([])
        expect(TouchCommands.break_link(nil)).to eq([])
      end
    end

    # Tooltips and the status line print these, so they must name the layer.
    describe '.describe' do
      it 'names the spell and where it is cast' do
        expect(TouchCommands.describe([:spell, 'hw', 'left leg external'])).to eq('cast Heal Wounds at left leg external')
        expect(TouchCommands.describe([:spell, 'vh', nil])).to eq('cast Vitality Healing')
      end

      it 'shows a command as sent' do
        expect(TouchCommands.describe([:command, 'take Navesi chest half'])).to eq('take Navesi chest half')
      end
    end

    # The status strip: who and what, short enough for the default width.
    describe '.task_label' do
      it 'names the patient and the task' do
        expect(TouchCommands.task_label(:take_all, 'Pazzlen')).to eq('Pazzlen: Take all')
        expect(TouchCommands.task_label(:touch, 'Pazzlen')).to eq('Pazzlen: Touch')
        expect(TouchCommands.task_label(:break, 'Pazzlen')).to eq('Pazzlen: Break link')
        expect(TouchCommands.task_label(:take_condition, 'Pazzlen', ['vitality'])).to eq('Pazzlen: Take vitality')
      end

      it 'says heal on the Self tab, with the wound layer' do
        expect(TouchCommands.task_label(:take_all, 'Self')).to eq('Self: Heal all')
        expect(TouchCommands.task_label(:take_wound, 'Self', [:fresh_internal, :left_leg])).to eq('Self: Heal left leg (fresh int)')
        expect(TouchCommands.task_label(:take_condition, 'Self', ['poison'])).to eq('Self: Flush poison')
      end

      it 'labels requests that are not about one patient' do
        expect(TouchCommands.task_label(:break_all, nil)).to eq('Cancel all links')
        expect(TouchCommands.task_label(:cast, nil, ['regen'])).to eq('Self: Cast Regenerate')
      end
    end

    describe '.status_text' do
      let(:step) { { action: [:spell, 'hw', 'chest external'], label: 'Self: Heal all', step: 2, steps: 9 } }

      it 'shows progress while running, "done" once sent, and where it stopped' do
        expect(TouchCommands.status_text(step, :running)).to eq('Self: Heal all 2/9')
        expect(TouchCommands.status_text(step.merge(step: 9), :done)).to eq('Self: Heal all - done')
        expect(TouchCommands.status_text(step.merge(step: 3), :stopped)).to eq('Self: Heal all - stopped at 3/9')
      end

      it 'leaves the counter off a one-step task' do
        one = { action: [:command, 'touch Pazzlen'], label: 'Pazzlen: Touch', step: 1, steps: 1 }

        expect(TouchCommands.status_text(one, :running)).to eq('Pazzlen: Touch')
        expect(TouchCommands.status_text(one, :stopped)).to eq('Pazzlen: Touch - stopped')
      end
    end
  end

  # Regression (Mahtra's re-review): a Cairo constant built while the script
  # loaded crashed a Lich started without GTK before it could print its own
  # "no GTK" message. The spec suite has no GTK or Cairo, like that Lich.
  describe 'TouchWindow without GTK' do
    it 'loads without touching Cairo or GTK' do
      expect(defined?(Cairo)).to be_nil
      expect { load_lic_class('touch.lic', 'TouchWindow') }.not_to raise_error
    end
  end

  # #7660 review: Touch with no tab open shows a hint instead of the removed
  # "who?" dialog. The suite has no GTK, so the window's widgets are stand-ins.
  describe 'TouchWindow#on_touch with no tab open' do
    before(:all) { load_lic_class('touch.lic', 'TouchWindow') }

    let(:intents) { Thread::Queue.new }
    let(:window) do
      instance = TouchWindow.allocate
      instance.instance_variable_set(:@intents, intents)
      instance.instance_variable_set(:@views, {})
      instance.instance_variable_set(:@notebook, double('notebook', n_pages: 0))
      %i[@status @spinner @stop].each { |name| instance.instance_variable_set(name, double(name.to_s).as_null_object) }
      instance
    end

    it 'names both ways to add a patient on the status strip' do
      allow(window).to receive(:show_activity).and_call_original

      window.send(:on_touch)

      expect(window).to have_received(:show_activity).with('TOUCH <name> or ;touch <name> adds a tab', nil, :done)
      expect(intents).to be_empty
    end

    it 'leaves the strip, its spinner and Stop alone while a step is running' do
      window.show_activity('Self: Cast Heal', 'cast Heal', :running)
      allow(window).to receive(:show_activity)

      window.send(:on_touch)

      expect(window).not_to have_received(:show_activity)
    end
  end

  # Regression: All on the Self tab queued one cast per wound, and Break could
  # not stop it, because it only cleared the queue between actions while each
  # cast sat in a fixed preparation wait.
  describe 'Touch stopping a cast' do
    before(:all) { load_lic_class('touch.lic', 'Touch') }

    let(:touch) do
      instance = Touch.allocate
      instance.instance_variable_set(:@intents, Thread::Queue.new)
      instance.instance_variable_set(:@pending, [])
      instance.instance_variable_set(:@immediate, [])
      instance.instance_variable_set(:@spells, {})
      instance.instance_variable_set(:@patients, {})
      %i[show_status drain_lines pause waitrt? fput].each { |name| allow(instance).to receive(name) }
      allow(DRCA).to receive(:prepare?).and_return(true)
      allow(DRCA).to receive(:cast?).and_return(true)
      instance
    end

    it 'releases the spell, skips the cast and drops the queue when Break comes during preparation' do
      touch.instance_variable_get(:@pending) << [:spell, 'hw', 'left arm internal']
      touch.instance_variable_get(:@intents) << [:break, 'Self']

      touch.send(:cast_on_self, 'hw', 'chest external')

      expect(touch).to have_received(:fput).with('release spell')
      expect(DRCA).not_to have_received(:cast?)
      expect(touch.instance_variable_get(:@pending)).to eq([])
    end

    it 'stops when the window is closed during preparation' do
      touch.instance_variable_get(:@intents) << [:quit]

      touch.send(:cast_on_self, 'hw', 'chest external')

      expect(DRCA).not_to have_received(:cast?)
      expect(touch.instance_variable_get(:@quitting)).to be true
    end

    it 'casts at the named layer after prep_time when one is set' do
      touch.instance_variable_set(:@spells, { 'hw' => { 'prep_time' => 0 } })

      touch.send(:cast_on_self, 'hw', 'chest external')

      expect(DRCA).to have_received(:cast?).with('cast chest external')
    end

    # In-game report: self casts went out before "You feel fully prepared to
    # cast your spell." With no prep_time the cast waits on the game's own
    # preparation timer, as DRCA does.
    it 'waits for the game to finish the preparation before casting' do
      timer = [3.0, 2.0, 1.0, 0.0]
      allow(touch).to receive(:checkcastrt) { timer.shift || 0.0 }
      allow(DRCA).to receive(:cast?) do
        expect(timer).to be_empty
        true
      end

      touch.send(:cast_on_self, 'hw', 'chest external')

      expect(DRCA).to have_received(:cast?).with('cast chest external')
    end

    it 'releases the spell when Break comes while waiting to be fully prepared' do
      allow(touch).to receive(:checkcastrt) do
        touch.instance_variable_get(:@intents) << [:stop]
        2.0
      end

      touch.send(:cast_on_self, 'hw', 'chest external')

      expect(touch).to have_received(:fput).with('release spell')
      expect(DRCA).not_to have_received(:cast?)
    end

    # In-game report: a TOUCH to check on the patient waited until a spell
    # being prepared was cast. Touches and breaks now skip the queue.
    it 'sends a touch at once while a spell is being prepared, then still casts' do
      sent = []
      allow(touch).to receive(:fput) { |command| sent << command }
      allow(DRCA).to receive(:cast?) { |command| sent << command }
      timer = [3.0, 2.0, 0.0]
      allow(touch).to receive(:checkcastrt) do
        touch.instance_variable_get(:@intents) << [:touch, 'Pazzlen'] if timer.size == 3
        timer.shift || 0.0
      end

      touch.send(:cast_on_self, 'regen', nil)

      expect(sent).to eq(['touch Pazzlen', 'cast'])
    end

    it 'sends a break at once, then releases the spell being prepared' do
      sent = []
      allow(touch).to receive(:fput) { |command| sent << command }
      allow(touch).to receive(:checkcastrt) do
        touch.instance_variable_get(:@intents) << [:break, 'Pazzlen']
        2.0
      end

      touch.send(:cast_on_self, 'regen', nil)

      expect(sent).to eq(['break Pazzlen', 'release spell'])
      expect(DRCA).not_to have_received(:cast?)
    end

    it 'keeps a touch out of the queue behind queued takes' do
      touch.send(:queue, [[:command, 'take Pazzlen chest']], 'Pazzlen: Take chest')
      touch.send(:handle, [:touch, 'Pazzlen'])

      expect(touch.instance_variable_get(:@pending).map { |step| step[:action] }).to eq([[:command, 'take Pazzlen chest']])
      expect(touch.instance_variable_get(:@immediate).map { |step| step[:action] }).to eq([[:command, 'touch Pazzlen']])
    end
  end

  describe 'TouchFigure' do
    let(:snapshot) do
      patient = TouchPatient.new('Navesi')
      patient.apply([:wound, 'Navesi', :fresh_external, :chest, 9])
      patient.apply([:poison, 'Navesi', 2])
      patient.snapshot
    end
    let(:options) { { include_internal: true, include_scars: true, click_amount: 'all' } }

    it "lays a 165-wide tab out on Genie Crutch's own grid" do
      layout = TouchFigure.layout(165.0)

      expect(layout[:vitality]).to eq([5, 5, 135.0, 17])
      expect(layout[:close]).to eq([144.0, 5, 17, 17])
      expect(layout[:figures][:fresh_external]).to eq([9.75, 25, 'Fresh External'])
      expect(layout[:figures][:scar_internal]).to eq([92.25, 175, 'Scar Internal'])
    end

    it 'spreads the figures out and widens the vitality bar on a wider tab' do
      layout = TouchFigure.layout(330.0)

      expect(layout[:vitality][2]).to eq(300.0)
      expect(layout[:figures][:scar_external].first).to eq(216.0)
    end

    it 'says what a wound is and exactly what clicking it sends' do
      text = TouchFigure.tooltip('Navesi', [:part, :fresh_external, :chest], snapshot, options)

      expect(text).to eq("Fresh External chest: severe (9/13)\nClick: take Navesi chest\nRight-click: take part, half or most")
    end

    it 'names the Self cast and offers no right-click on the Self tab' do
      text = TouchFigure.tooltip('Self', [:part, :scar_internal, :neck], { wounds: { scar_internal: { neck: 3 } } }, options)

      expect(text).to eq("Scar Internal neck: minor (3/13)\nClick: cast Heal Scars at neck internal")
    end

    it 'says an unhurt part has no wound' do
      expect(TouchFigure.tooltip('Navesi', [:part, :scar_external, :tail], snapshot, options)).to eq('Scar External tail: no wound')
    end

    it 'shows the poison count on P' do
      expect(TouchFigure.tooltip('Navesi', [:poison], snapshot, options)).to eq("Poisoned (2)\nClick: take Navesi poison")
    end

    it 'colors vitality green when full and red when nearly gone' do
      expect(TouchFigure.vitality_level(100)).to eq(1)
      expect(TouchFigure.vitality_level(95)).to eq(2)
      expect(TouchFigure.vitality_level(5)).to eq(11)
      expect(TouchFigure.vitality_level(0)).to eq(11)
    end

    it "draws an unhurt eye in the head's color, and lights it with the head" do
      levels = { head: 6 }

      expect(TouchFigure.part_level(levels, :left_eye)).to eq(6)
      expect(TouchFigure.targets_part?([:part, :fresh_external, :head], levels, :fresh_external, :left_eye)).to be true
      expect(TouchFigure.targets_part?([:part, :fresh_external, :head], { head: 6, left_eye: 2 }, :fresh_external, :left_eye)).to be false
    end
  end

  # The GTK window draws from TouchFigure too; its own methods are unchanged.
  describe 'TouchWindow (GTK) reading TouchFigure' do
    before(:all) { load_lic_class('touch.lic', 'TouchWindow') }

    let(:window) do
      instance = TouchWindow.allocate
      patient = TouchPatient.new('Navesi')
      patient.apply([:wound, 'Navesi', :fresh_internal, :left_leg, 7])
      instance.instance_variable_set(:@views, { 'Navesi' => { snapshot: patient.snapshot, hover: nil, pressed: nil } })
      instance.instance_variable_set(:@options, { include_internal: true, include_scars: true, click_amount: 'all' })
      instance
    end

    it 'keeps its colors as Cairo channels' do
      expect(TouchWindow::LEVEL_COLORS[11]).to eq([1.0, 0.0, 0.0])
      expect(TouchWindow::HOVER_COLOR).to eq([127 / 255.0, 1.0, 212 / 255.0])
    end

    it "scales a widget's allocation onto the grid" do
      layout = window.send(:tab_layout, double('area', allocated_width: 330, allocated_height: 652))

      expect(layout[:scale]).to eq(2.0)
      expect(layout[:vitality]).to eq([5, 5, 135.0, 17])
    end

    it 'finds the wound under the pointer and its tooltip' do
      layout = window.send(:tab_layout, double('area', allocated_width: 165, allocated_height: 326))
      left_leg = window.send(:hit_test, 'Navesi', layout, 9.75 + 38, 175 + 110)

      expect(left_leg).to eq([:part, :fresh_internal, :left_leg])
      expect(window.send(:tooltip_for, 'Navesi', left_leg)).to start_with('Fresh Internal left leg: damaging (7/13)')
    end
  end

  # Which window a Lich gets: WebUI when it has one, else GTK, else none.
  describe 'TouchView.kind' do
    before(:all) { load_lic_module('touch.lic', 'TouchView') }

    def webui_lich(version: '2.54.0', presentation: true)
      api = Module.new { def self.webui_contract_version; end }
      allow(api).to receive(:webui_contract_version).and_return(version)
      webui = Module.new { def self.presentation_enabled?; end }
      allow(webui).to receive(:presentation_enabled?).and_return(presentation)
      stub_const('Harness::Lich::API', api)
      stub_const('Harness::Lich::WebUI', webui)
    end

    before { hide_const('Gtk') }

    it 'picks the WebUI window on a Lich with WebUI, even where Gtk is defined (there, a layer over WebUI)' do
      webui_lich
      stub_const('Gtk', Module.new)

      expect(TouchView.kind).to eq(:webui)
    end

    it 'picks GTK on 5.26.0, whose Lich::API has no webui_contract_version' do
      stub_const('Harness::Lich::API', Module.new)
      stub_const('Gtk', Module.new)

      expect(TouchView.kind).to eq(:gtk)
    end

    it 'picks GTK when the WebUI contract is a major version this script was not written for' do
      webui_lich(version: '3.0.0')
      stub_const('Gtk', Module.new)

      expect(TouchView.kind).to eq(:gtk)
    end

    it 'has no window when WebUI presentation is off and there is no Gtk (--no-gui)' do
      webui_lich(presentation: false)

      expect(TouchView.kind).to be_nil
    end

    it 'has no window on an older Lich started with --no-gui' do
      expect(TouchView.kind).to be_nil
    end
  end

  describe 'Touch with no window to show' do
    before(:all) do
      load_lic_module('touch.lic', 'TouchView')
      load_lic_class('touch.lic', 'Touch')
    end

    it 'says why and stops before touching the game' do
      allow(TouchView).to receive(:kind).and_return(nil)
      allow(Lich::Messaging).to receive(:msg)

      expect { Touch.new(nil) }.to raise_error(SystemExit)
      expect(Lich::Messaging).to have_received(:msg)
        .with('bold', 'touch: this Lich can show no windows (no WebUI or GTK, as when started with --no-gui), so the window cannot open.')
    end
  end

  describe 'TouchGtkView' do
    before(:all) { load_lic_class('touch.lic', 'TouchGtkView') }

    it 'hands every call to the GTK thread, as the script always did' do
      gtk = Module.new { def self.queue; end }
      queued = []
      allow(gtk).to receive(:queue) { |&block| queued << block }
      stub_const('Gtk', gtk)
      window = double('TouchWindow', show_patient: nil, show_activity: nil, destroy: nil)
      view = TouchGtkView.new(window)

      view.show_patient('Navesi', { vitality: 90 })
      view.show_activity('Ready', nil, :done)
      view.close

      expect(window).not_to have_received(:show_patient)
      queued.each(&:call)
      expect(window).to have_received(:show_patient).with('Navesi', { vitality: 90 })
      expect(window).to have_received(:show_activity).with('Ready', nil, :done)
      expect(window).to have_received(:destroy)
    end
  end

  # The WebUI window against stand-ins for Lich's WebUI: the page it registers,
  # the tree its render block builds, and what its callbacks queue.
  describe 'TouchWebWindow' do
    before(:all) do
      load_lic_class('touch.lic', 'TouchWebWindow')
      load_lic_class('touch.lic', 'Touch')
    end

    # Records a render the way Lich's TreeBuilder runs one: each component's
    # block runs with the builder as self, so the render must not call its
    # own methods unqualified inside a block.
    let(:builder_class) do
      Class.new do
        attr_reader :root, :facilities

        def initialize
          @root = { type: :page, children: [] }
          @stack = [@root]
          @facilities = {}
        end

        def presentation(value)
          @facilities[:presentation] = value
        end

        def method_missing(type, key: nil, slot: nil, on: {}, **props, &block)
          node = { type: type, key: key, slot: slot, props: props, on: on, children: [] }
          @stack.last[:children] << node
          if block
            @stack << node
            instance_exec(node, &block)
            @stack.pop
          end
          node
        end

        def respond_to_missing?(*)
          true
        end
      end
    end

    let(:event_class) { Struct.new(:payload) }
    let(:intents) { Thread::Queue.new }
    let(:page) { double('page', refresh_definition: nil) }
    let(:scheduler) { double('scheduler', schedule: nil) }
    let(:owner) { Object.new }
    let(:api) do
      Module.new do
        def self.webui_page(**); end
        def self.webui_refresh(_page); end
        def self.webui_start; end
        def self.webui_open(page:); end
      end
    end
    let(:webui) do
      Module.new do
        def self.close(_page); end
        def self.callback_scheduler(owner:); end
      end
    end
    let(:state) { { 'options' => Touch::DEFAULT_OPTIONS.dup, 'width' => 260, 'height' => 440, 'x' => 10, 'y' => 20 } }
    let(:window) { TouchWebWindow.new(owner, intents, state) }

    before do
      stub_const('Harness::Lich::API', api)
      stub_const('Harness::Lich::WebUI', webui)
      stub_const('Harness::Lich::WebUI::Error', Class.new(StandardError))
      allow(api).to receive(:webui_page) do |**args, &render|
        @page_args = args
        @render_block = render
        page
      end
      allow(api).to receive(:webui_refresh)
      allow(api).to receive(:webui_start)
      allow(api).to receive(:webui_open).and_return(true)
      allow(webui).to receive(:close)
      allow(webui).to receive(:callback_scheduler).and_return(scheduler)
    end

    def render
      builder = builder_class.new
      @render_block.call(builder)
      builder
    end

    def find(node, key)
      return node if node[:key] == key

      node[:children].each do |child|
        found = find(child, key)
        return found if found
      end
      nil
    end

    def find_type(node, type)
      return node if node[:type] == type

      node[:children].each do |child|
        found = find_type(child, type)
        return found if found
      end
      nil
    end

    def fire(node, event, payload = {})
      node[:on].fetch(event).call(event_class.new(payload))
    end

    def drain
      items = []
      items << intents.pop until intents.empty?
      items
    end

    def patient(name, *wounds)
      record = TouchPatient.new(name)
      wounds.each { |type, part, level| record.apply([:wound, name, type, part, level]) }
      record.snapshot
    end

    it 'registers its page for the script, at the saved spot, raised to the size its toolbar needs' do
      window

      expect(@page_args).to include(owner: owner, id: 'touch', title: 'Touch')
      expect(@page_args[:props]).to include(bare: true, size: [400, 440], position: [10, 20], min_width: 400)
      expect(@page_args[:on].keys).to contain_exactly(:close, :configure)
    end

    it 'renders, starts the WebUI host and opens the window, in that order' do
      window.open

      expect(api).to have_received(:webui_refresh).with(page).ordered
      expect(api).to have_received(:webui_start).ordered
      expect(api).to have_received(:webui_open).with(page: page).ordered
    end

    it 'says how to add a patient while there are no tabs' do
      window
      tree = render.root

      expect(find(tree, 'hint-title')[:props][:content]).to eq('No patients yet')
      expect(find_type(tree, :tabs)).to be_nil
      expect(find(tree, 'activity')[:props][:content]).to eq('Ready')
    end

    it "draws the shown patient's figures, with a region per target carrying its tooltip" do
      window.show_patient('Navesi', patient('Navesi', [:fresh_external, :chest, 9]))
      tree = render.root
      figure = find(tree, 'figure-Navesi')
      regions = figure[:props][:layers].select { |layer| layer[:kind] == 'region' }

      expect(find_type(tree, :tabs)[:props][:names]).to eq(['Navesi'])
      expect(figure[:props]).to include(context_menu: 'wound-menu', surface_events: true)
      expect(regions.size).to eq(60) # 14 parts (no tail) on each of four figures, plus four boxes
      expect(regions.find { |region| region[:key] == 'w.fresh_external.chest' }[:label]).to start_with('Fresh External chest: severe (9/13)')
      expect(page).to have_received(:refresh_definition).with(hash_including(title: 'Touch - Navesi'))
    end

    it 'gives the Self tab no right-click menu, and draws only the shown tab' do
      window.show_patient('Navesi', patient('Navesi'))
      window.show_patient('Self', patient('Self'))
      tree = render.root

      expect(find_type(tree, :tabs)[:props]).to include(names: %w[Navesi Self], selected: 1)
      expect(find(tree, 'figure-Self')[:props]).not_to have_key(:context_menu)
      expect(find(tree, 'idle-Navesi')[:props][:content]).to eq('')
    end

    it 'queues a left-click on a wound for the script, with the Take options' do
      window.show_patient('Navesi', patient('Navesi', [:fresh_external, :chest, 9]))
      fire(find(render.root, 'figure-Navesi'), :region_activate, region: 'w.fresh_external.chest')

      expect(drain).to eq([[:take_wound, 'Navesi', :fresh_external, :chest, 'auto', Touch::DEFAULT_OPTIONS.transform_keys(&:to_sym)]])
    end

    it 'treats a left-click with a modifier held as a plain left-click, as GTK did' do
      window.show_patient('Navesi', patient('Navesi'))
      fire(find(render.root, 'figure-Navesi'), :surface_activate,
           x: 1, y: 1, button: 'primary', modifiers: ['meta'], region: 'b.vitality')

      expect(drain.map { |intent| intent.first(3) }).to eq([[:take_condition, 'Navesi', 'vitality']])
    end

    it 'remembers the right-clicked wound, and its menu takes part of that wound' do
      window.show_patient('Navesi', patient('Navesi', [:scar_internal, :neck, 4]))
      fire(find(render.root, 'figure-Navesi'), :surface_activate,
           x: 1, y: 1, button: 'secondary', modifiers: [], region: 'w.scar_internal.neck')
      tree = render.root

      expect(find(tree, 'wound-heading')[:props][:label]).to eq('Scar Internal neck')
      expect(find(tree, 'wound-most')[:props][:disabled]).to be false
      fire(find(tree, 'wound-most'), :activate)
      expect(drain.map { |intent| intent.first(5) }).to eq([[:take_wound, 'Navesi', :scar_internal, :neck, 'most']])
    end

    it 'disables the wound menu after a right-click off a wound' do
      window.show_patient('Navesi', patient('Navesi'))
      fire(find(render.root, 'figure-Navesi'), :surface_activate, x: 1, y: 1, button: 'secondary', modifiers: [])

      expect(find(render.root, 'wound-part')[:props][:disabled]).to be true
      expect(drain).to be_empty
    end

    it 'sends Break on a click and LINK ALL CANCEL on a right-click' do
      window.show_patient('Navesi', patient('Navesi'))
      breaker = find(render.root, 'break')

      fire(breaker, :activate)
      fire(breaker, :pointer_press, button: 3)
      fire(breaker, :pointer_press, button: 1)

      expect(drain).to eq([[:break, 'Navesi'], [:break_all]])
    end

    it 'keeps the Take options and the left-click amount, and closes the dropdown after each' do
      window.show_patient('Navesi', patient('Navesi'))
      tree = render.root
      take = tree[:children].first[:children].first[:children].find { |node| node[:props][:label] == 'Take' }

      fire(find(tree, 'opt-half_on_major'), :change, value: true)
      fire(find(render.root, 'amount-most'), :change, value: true)
      fire(find(render.root, 'take-minor'), :activate)

      expect(window.state['options']).to include('half_on_major' => true, 'click_amount' => 'most')
      expect(drain).to eq([[:take_minor, 'Navesi', Touch::DEFAULT_OPTIONS.transform_keys(&:to_sym).merge(half_on_major: true, click_amount: 'most')]])
      expect(find(render.root, take[:key])).to be_nil
    end

    it 'opens the link menu where a patient tab was right-clicked, but not on Self' do
      window.show_patient('Self', patient('Self'))
      window.show_patient('Navesi', patient('Navesi'))
      tabs = find_type(render.root, :tabs)

      fire(tabs, :tab_pointer, tab: 'Self', x: 5, y: 6, button: 3, click_count: 1)
      expect(render.root[:children].map { |node| node[:key] }).not_to include(a_string_starting_with('tab-menu-'))

      fire(tabs, :tab_pointer, tab: 'Navesi', x: 5, y: 6, button: 3, click_count: 1)
      menu = render.root[:children].find { |node| node[:key].to_s.start_with?('tab-menu-') }
      expect(menu[:props]).to include(menu: :context, open: true, popup_position: [5, 6])
      fire(menu[:children].find { |node| node[:props][:label] == 'Link Unity' }, :activate)
      expect(drain).to eq([[:link, 'Navesi', 'unity']])
    end

    it 'closes a tab from its close box and tells the script' do
      window.show_patient('Navesi', patient('Navesi'))
      fire(find(render.root, 'figure-Navesi'), :region_activate, region: 'b.close')

      expect(drain).to eq([[:closed, 'Navesi']])
      expect(find_type(render.root, :tabs)).to be_nil
    end

    it 'shows a busy bar and Stop while a step runs, and Stop queues a stop' do
      window.show_activity('Navesi: Take all 2/9', 'take Navesi chest', :running)
      tree = render.root

      expect(find(tree, 'busy')[:props][:hidden]).to be false
      expect(find(tree, 'activity')[:props][:tooltip]).to eq("Navesi: Take all 2/9\nNow: take Navesi chest")
      fire(find(tree, 'stop'), :activate)
      expect(drain).to eq([[:stop]])
    end

    it 'keeps a key the contract accepts for a name with an apostrophe' do
      expect(TouchWebWindow.key_for("O'Brien")).to eq('O_27Brien')
    end

    it 'quits the script when the window is closed, and the script then stops reading it' do
      window
      @page_args[:on][:close].call(event_class.new({ reason: 'user' }))

      expect(drain).to eq([[:quit]])
      window.refresh
      expect(api).not_to have_received(:webui_refresh)
    end

    it 'saves the size and an on-screen position from the host' do
      window
      @page_args[:on][:configure].call(event_class.new({ width: 640, height: 700, position: [-32_000, -32_000] }))

      expect(window.state).to include('width' => 640, 'height' => 700, 'x' => 10, 'y' => 20)
    end

    it 'closes its own page, leaving the shared WebUI host running' do
      window.close

      expect(webui).to have_received(:close).with(page)
    end

    it 'reports a failed update in the game window once, and goes on' do
      allow(api).to receive(:webui_refresh).and_raise(Lich::WebUI::Error, 'too big')
      allow(Lich::Messaging).to receive(:msg)

      2.times { window.show_activity('x', nil, :done) }

      expect(Lich::Messaging).to have_received(:msg).with('bold', 'touch: the window could not update (Error: too big)').once
    end

    # The script thread, as Touch runs it: what the window queued becomes game
    # actions there, and closing the window ends the loop and closes the page.
    describe 'driven by Touch' do
      let(:touch) do
        instance = Touch.allocate
        instance.instance_variable_set(:@intents, intents)
        instance.instance_variable_set(:@pending, [])
        instance.instance_variable_set(:@immediate, [])
        instance.instance_variable_set(:@patients, {})
        instance.instance_variable_set(:@window, window)
        instance
      end

      it 'turns a wound-menu choice into a TAKE on the script thread' do
        window.show_patient('Navesi', patient('Navesi', [:fresh_external, :chest, 9]))
        fire(find(render.root, 'figure-Navesi'), :surface_activate,
             x: 1, y: 1, button: 'secondary', modifiers: [], region: 'w.fresh_external.chest')
        fire(find(render.root, 'wound-half'), :activate)

        expect(touch.send(:drain_intents)).to be true
        expect(touch.instance_variable_get(:@pending).map { |step| step[:action] }).to eq([[:command, 'take Navesi chest half']])
      end

      it 'stops the loop on close, then saves the window state and closes the page' do
        stub_const('Vars', {})
        allow(DownstreamHook).to receive(:remove)
        allow(UpstreamHook).to receive(:remove)
        @page_args || window
        @page_args[:on][:close].call(event_class.new({ reason: 'user' }))

        expect(touch.send(:drain_intents)).to be false
        touch.send(:shutdown)
        expect(Vars['touch_window']).to include('options' => Touch::DEFAULT_OPTIONS)
        expect(webui).to have_received(:close).with(page)
      end

      it 'opens the window as the script, and says so and stops when Lich cannot open it' do
        allow(api).to receive(:webui_open).and_return(false)
        allow(Lich::Messaging).to receive(:msg)
        touch.instance_variable_set(:@window, nil)
        touch.instance_variable_set(:@view_kind, :webui)
        allow(touch).to receive(:load_state).and_return(state)

        expect { touch.send(:open_window) }.to raise_error(SystemExit)
        expect(@page_args[:owner]).to have_attributes(name: 'test-script')
        expect(Lich::Messaging).to have_received(:msg).with('bold', 'touch: could not open the window: Lich could not open a WebUI window')
      end
    end
  end
end
